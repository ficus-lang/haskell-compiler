{-# LANGUAGE LambdaCase #-}
-- | The rules (docs/T5-TRANSLATOR-DESIGN.md section 3, in the forms of section 9.3). Implemented: R1-R8, R17, R19-R21.
-- Whatever no implemented rule covers becomes a 'Hole' with the rule that would cover it; nothing is guessed.
module T5.Translate (Cx(..), translateDecls, Emitted(..), issuesOf, siblings) where

import Control.Monad (foldM, forM, forM_)
import Control.Monad.State.Strict (State, get, modify', put, runState)
import Data.Char (ord)
import Data.Foldable (toList)
import Data.Graph (SCC(..), stronglyConnComp)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust)
import qualified Data.Set as Set

import GHC.Data.FastString (unpackFS)
import GHC.Hs hiding (Pat)
import GHC.Types.Basic (Boxity(..))
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (RdrName(..), rdrNameOcc)
import GHC.Types.SourceText (IntegralLit(..), FractionalLit, rationalFromFractionalLit)
import GHC.Types.SrcLoc

import T5.Exhaust
import T5.Fic
import T5.Fixity
import T5.Front
import T5.Generic
import T5.Names
import T5.Project
import T5.Types


data Cx = Cx
  { cxProj :: Project
  , cxMod :: HMod
  , cxTable :: Table
  , cxModules :: Map.Map String String        -- ^ Haskell module -> Ficus module
  }


-- | What replaces a local: record patterns on aliases bind their variables to field selections (R3).
type Env = Map.Map Int Exp


data St = St { stFresh :: Int, stIssues :: Set.Set Issue }

type Tr = State St


type Rhs = GRHSs GhcPs (LHsExpr GhcPs)

type Matches = MatchGroup GhcPs (LHsExpr GhcPs)



-- ISSUES AND NAMES


hole :: Kind -> String -> String -> Pos -> Tr Exp
hole k r w p = Hole <$> issue k r w p


issue :: Kind -> String -> String -> Pos -> Tr Issue
issue k r w p = do
  let i = Issue k r w p
  modify' (\s -> s { stIssues = Set.insert i (stIssues s) })
  pure i


note :: String -> String -> Pos -> Tr ()
note r w p = () <$ issue Note r w p


freshId :: Tr Int
freshId = do
  s <- get
  put s { stFresh = stFresh s - 1 }
  pure (stFresh s)


fresh :: String -> Tr Loc
fresh base = (\i -> Loc i base) <$> freshId


occS :: RdrName -> String
occS = occNameString . rdrNameOcc


nameAt :: LocatedN RdrName -> Pos
nameAt = posOf . locA


exprAt :: LHsExpr GhcPs -> Pos
exprAt (L l _) = posOf (locA l)


locOf :: Cx -> LocatedN RdrName -> Loc
locOf cx n =
  case identAt (hmHie (cxMod cx)) (nameAt n) s of
    Just i -> Loc (nrKey (idName i)) s
    Nothing -> byName s
  where
    s = occS (unLoc n)


-- | When HIE has no identifier (generated code), binder and use still meet through the name.
byName :: String -> Loc
byName s = Loc (negate (1000000000 + foldl (\h c -> (h * 31 + ord c) `mod` 99999989) 7 s)) s


data Res = RLocal Loc | RProj QName Ref | RLib NameRef | RNone String


resolve :: Cx -> LocatedN RdrName -> Res
resolve cx n =
  case identAt (hmHie (cxMod cx)) (nameAt n) s of
    Just i -> case idName i of
      r | Just m <- nrMod r -> case Map.lookup m (cxModules cx) of
            Just fm -> RProj (m, s) (Ref (if m == hmName (cxMod cx) then "" else fm) qual (topName (cxProj cx) m s))
            Nothing -> RLib r
        | otherwise -> RLocal (Loc (nrKey r) s)
    Nothing -> RNone s
  where
    s = occS (unLoc n)
    qual = case unLoc n of
      Qual m _ -> Just (moduleNameString m)
      _ -> Nothing


-- | The instantiated type of a name occurrence, and its declared type.
nameTypes :: Cx -> LocatedN RdrName -> Maybe (Ty, Ty)
nameTypes cx n = case typesAt (hmHie (cxMod cx)) (nameAt n) of
  ts@(t : _) -> Just (t, last ts)
  [] -> (\t -> (t, t)) <$> (idTy =<< identAt (hmHie (cxMod cx)) (nameAt n) (occS (unLoc n)))


-- | A table row whose conditions hold for the instantiated type.
tableRow :: Cx -> String -> NameRef -> Maybe Ty -> Maybe Row
tableRow cx kind n ty = case filter (all holds . rowConds) (rowsFor (cxTable cx) kind n) of
  r : _ -> Just r
  [] -> Nothing
  where
    holds (Cond place want) = case splitAll <$> ty of
      Nothing -> False
      Just (as, r) -> case place of
        Nothing -> is want r
        Just i -> case drop (i - 1) as of { a : _ -> is want a; [] -> False }
    -- a function type's result may be a synonym for another function type; the conditions only look at real arrows
    splitAll = splitFun
    is want t
      | isStringTy (cxProj cx) t = want == "String"
      | otherwise = fmap nrOcc (tyHead (expand (cxProj cx) t)) == Just want


libRef :: Row -> Ref
libRef r = let (m, n) = rowFicus r in Ref m (if defaultExposed m n then Nothing else Just m) n


builtin :: String -> String -> Exp
builtin m n = Var (builtinRef m n)


builtinRef :: String -> String -> Ref
builtinRef m n = Ref m (if defaultExposed m n then Nothing else Just m) n


isBuiltin :: String -> Exp -> Bool
isBuiltin n = \case { Var (Ref m _ s) -> m `elem` ["Basics", "Maybe", "Result"] && s == n; _ -> False }


siblings :: Cx -> Siblings
siblings cx r
  | refHome r `elem` ["Basics", "Maybe", "Result"] = Map.lookup (refName r) builtins
  | otherwise = Map.lookup (refHome r, refName r) project
  where
    b m ns = [ (n, [ (Ref m Nothing k, a) | (k, a) <- ns ]) | (n, _) <- ns ]
    builtins = Map.fromList (b "Basics" [("True", 0), ("False", 0)] ++ b "Basics" [("LT", 0), ("EQ", 0), ("GT", 0)]
      ++ b "Maybe" [("Just", 1), ("Nothing", 0)] ++ b "Result" [("Ok", 1), ("Err", 1)])
    project = Map.fromList
      [ ((home m, conName cx (m, ciName c)), [ (Ref (home m) Nothing (conName cx (m, ciName k)), ficusArity k) | k <- tiCons t ])
      | ((m, _), t) <- Map.toList (prTypes (cxProj cx)), Map.member m (cxModules cx), c <- tiCons t ]
    home m = if m == hmName (cxMod cx) then "" else Map.findWithDefault m m (cxModules cx)
    ficusArity k = if isJust (ciFields k) then 1 else ciArity k


-- | A constructor's or type's name, after the table's renames.
conName, typeName :: Cx -> QName -> String
conName cx (m, n) = renamed cx "con" m n
typeName cx (m, n) = renamed cx "type" m n

renamed :: Cx -> String -> String -> String -> String
renamed cx kind m n = case rowsFor (cxTable cx) kind (NameRef (Just m) n 0) of
  r : _ -> snd (rowFicus r)
  [] -> mangle n


conRef :: Cx -> QName -> Ref -> Ref
conRef cx q r = r { refName = conName cx q }


-- | How a project constructor is represented (R3).
data ConKind = Plain | Alias [String] | WithRecord [String]

conKind :: Cx -> ConInfo -> ConKind
conKind cx c = case ciFields c of
  Nothing -> Plain
  Just fs | maybe False tiAlias (Map.lookup (ciType c) (prTypes (cxProj cx))) -> Alias (map fieldName fs)
          | otherwise -> WithRecord (map fieldName fs)



-- EXPRESSIONS


app :: Exp -> [Exp] -> Exp
app f [] = f
app (App f xs) ys = App f (xs ++ ys)
app f xs = App f xs


expr :: Cx -> Env -> LHsExpr GhcPs -> Tr Exp
expr cx env top@(L l e) = case e of
  HsVar _ n -> applyName cx env n []
  HsPar _ x -> expr cx env x
  HsLit _ lit -> literal cx top lit
  HsOverLit _ (OverLit _ v) -> overLiteral cx top v
  HsApp {} -> spine cx env top []
  OpApp {} -> tree (opTree (cxProj cx) (hmHie (cxMod cx)) top)
  NegApp {} -> tree (opTree (cxProj cx) (hmHie (cxMod cx)) top)
  HsLam _ LamSingle mg | [L _ m] <- unLoc (mg_alts mg) -> lambda m
  HsLam _ LamCase mg -> do
    x <- fresh "x"
    b <- caseOf cx env (Local x) mg pos
    pure (Lam [PVar x] b)
  HsLam {} -> un "R5" "\\cases"
  HsIf _ c a b -> If <$> expr cx env c <*> expr cx env a <*> expr cx env b
  HsMultiIf _ gs -> do
    h <- freshId
    closeHop pos h =<< guardChain cx env gs h
  HsCase _ s mg -> do
    s' <- expr cx env s
    caseOf cx env s' mg pos
  HsLet _ bs b -> localBinds cx env bs (\env' -> expr cx env' b)
  ExplicitTuple _ as Boxed -> tuple as
  ExplicitTuple {} -> un "A2" "unboxed tuple"
  ExplicitList _ xs
    | Just t <- typeOf top, isStringTy (cxProj cx) t, not (null xs) -> probes xs >> un "R15" "String used as a list: literal"
    | otherwise -> Lst <$> mapM (expr cx env) xs
  ArithSeq _ _ info -> arith info
  HsDo _ ListComp ss -> listComp cx env (unLoc ss) pos
  HsDo _ _ ss -> do
    probeStmts cx env (unLoc ss)
    let monad = maybe "unknown" (nrOccOr . fst) (doMonad (cxProj cx) (hmHie (cxMod cx)) (unLoc ss))
    hole Pending "R9" ("do block in " ++ monad) pos
  RecordCon { rcon_con = c, rcon_flds = fs } -> recordCon c fs
  RecordUpd { rupd_expr = r, rupd_flds = RegularRecUpdFields _ fs } -> do
    vs <- forM fs $ \(L _ f) -> (,) (unLoc (hfbLHS f)) <$> expr cx env (hfbRHS f)
    r' <- expr cx env r
    recordUpdate r' [ (rdrNameAmbiguousFieldOcc n, v) | (n, v) <- vs ]
  SectionL _ x o -> do
    x' <- expr cx env x
    v <- fresh "v"
    Lam [PVar v] <$> operator o [x', Local v]
  SectionR _ o x -> do
    x' <- expr cx env x
    v <- fresh "v"
    Lam [PVar v] <$> operator o [Local v, x']
  ExprWithTySig _ x _ -> note "R26" "expression signature dropped" pos >> expr cx env x
  HsPragE _ _ x -> expr cx env x
  HsUntypedSplice _ (HsQuasiQuote _ n _) -> hole Pending "R13" ("quasiquote [" ++ occS n ++ "|") pos
  HsUntypedSplice _ (HsUntypedSpliceExpr _ x) -> un "R13" ("splice of " ++ headName x)
  HsAppType _ x _ -> probes [x] >> un "R18" "type application"
  _ -> un "-" (constructorName e)
  where
    pos = posOf (locA l)
    un = \r w -> hole Unmapped r w pos
    probes = mapM_ (expr cx env)
    typeOf = exprType (cxProj cx) (hmHie (cxMod cx))
    nrOccOr t = maybe "a variable monad" nrOcc (tyHead t)

    lambda m = do
      (ps, sub, decs) <- patterns cx (m_pats m)
      if all (irrefutable (siblings cx)) ps
        then do
          h <- freshId
          b <- rhs cx (Map.union sub env) (m_grhss m) h
          Lam ps . letIn decs <$> closeHop pos h b
        else un "R5" "refutable pattern in a lambda"

    tuple as
      | length as > 3 = probes [ x | Present _ x <- as ] >> un "R3" ("tuple of " ++ show (length as))
      | otherwise = do
          parts <- forM as $ \case
            Present _ x -> (,) [] <$> expr cx env x
            Missing _ -> (\v -> ([PVar v], Local v)) <$> fresh "v"
          let ps = concatMap fst parts
          pure (if null ps then Tup (map snd parts) else Lam ps (Tup (map snd parts)))

    arith = \case
      FromTo a b | Just t <- typeOf a, isInt t -> (\x y -> App (builtin "List" "range") [x, y]) <$> expr cx env a <*> expr cx env b
                 | otherwise -> probes [a, b] >> un "R20" "range of another type than Int"
      From a -> probes [a] >> un "R20" "infinite range"
      FromThen a b -> probes [a, b] >> un "R20" "infinite range with a step"
      FromThenTo a b c -> probes [a, b, c] >> un "R20" "range with a step"
    isInt t = fmap nrOcc (tyHead (expand (cxProj cx) t)) == Just "Int"

    -- operator chains, with their fixities resolved
    tree = \case
      Leaf x -> expr cx env x
      NegTree (Leaf x@(L _ (HsOverLit _ (OverLit _ v)))) -> negative <$> overLiteral cx x v
      NegTree x -> Neg <$> tree x
      Node a o b
        | Just s <- opName o, s `elem` ["$", "$!"] -> do
            b' <- tree b
            dollar a b'
        | otherwise -> do
            a' <- tree a
            b' <- tree b
            operator o [a', b']

    negative = \case { Num n -> Num ('-' : n); x -> Neg x }

    -- `f a $ b`: b is one more argument of f, so that rules that look at all arguments see it; the `<|` is kept
    dollar a b' = case a of
      Leaf x -> do
        f <- spine cx env x [b']
        pure $ case f of
          App g as | length as > 0, last as == b', not (atomic b') ->
            Bin "<|" (app g (init as)) b'
          _ -> f
      _ -> do
        f <- tree a
        pure (if atomic b' then app f [b'] else Bin "<|" f b')

    operator o as = case unLoc o of
      HsVar _ n -> applyName cx env n as
      _ -> (`app` as) <$> expr cx env o

    recordCon c fs = do
      vs <- forM (rec_flds fs) $ \(L _ f) -> (,) (fieldName (occS (unLoc (foLabel (unLoc (hfbLHS f)))))) <$> expr cx env (hfbRHS f)
      case (rec_dotdot fs, resolve cx c) of
        (Nothing, RProj q r) | Just ci <- Map.lookup q (prCons (cxProj cx)) -> case conKind cx ci of
          Alias names | length names == length vs -> pure (Rec vs)
          WithRecord names | length names == length vs -> pure (App (Var (conRef cx q r)) [Rec vs])
          _ -> un "R3" "record construction with missing fields"
        _ -> un "R3" "record construction of a library type"

    recordUpdate r fs = case fs of
      (n, _) : _ | RProj q _ <- resolve cx n, Just [t] <- Map.lookup q (prFields (cxProj cx)), Just ti <- Map.lookup t (prTypes (cxProj cx)) -> do
        let vs = [ (fieldName (occS (unLoc f)), v) | (f, v) <- fs ]
        if tiAlias ti then updateOf r vs else case tiCons ti of
          [c] -> do
            x <- fresh "r"
            let con = conRefOf (fst t, ciName c)
            pure (Case r [(PCon con [PVar x], App (Var con) [Upd (Local x) vs])])
          _ -> un "R3" "update of a record with several constructors"
      _ -> un "R3" "update of an unknown record"
    updateOf r vs = case r of
      Local _ -> pure (Upd r vs)
      _ -> do
        x <- fresh "r"
        pure (Let [Fun x Nothing [] r] (Upd (Local x) vs))
    conRefOf q@(m, _) = Ref (if m == hmName (cxMod cx) then "" else Map.findWithDefault m m (cxModules cx)) Nothing (conName cx q)


rdrNameAmbiguousFieldOcc :: AmbiguousFieldOcc GhcPs -> LocatedN RdrName
rdrNameAmbiguousFieldOcc = \case
  Unambiguous _ n -> n
  Ambiguous _ n -> n


-- | The function at the head of an application, as written.
headName :: LHsExpr GhcPs -> String
headName (L _ e) = case e of
  HsApp _ f _ -> headName f
  HsPar _ x -> headName x
  HsVar _ n -> case unLoc n of
    Qual m o -> moduleNameString m ++ "." ++ occNameString o
    r -> occS r
  _ -> "an expression"


constructorName :: HsExpr GhcPs -> String
constructorName = \case
  HsUnboundVar {} -> "typed hole"
  HsTypedBracket {} -> "Template Haskell quote"
  HsUntypedBracket {} -> "Template Haskell quote"
  HsTypedSplice {} -> "Template Haskell splice"
  ExplicitSum {} -> "unboxed sum"
  _ -> "expression form"


atomic :: Exp -> Bool
atomic = \case
  Local _ -> True
  Var _ -> True
  Num _ -> True
  Str _ -> True
  Chr _ -> True
  Tup _ -> True
  Lst _ -> True
  Rec _ -> True
  Acc _ -> True
  Get _ _ -> True
  _ -> False


-- | An application: the head and all its arguments, through parentheses and `$`.
spine :: Cx -> Env -> LHsExpr GhcPs -> [Exp] -> Tr Exp
spine cx env (L l e) args = case e of
  HsApp _ f x
    | Just (which, func, start) <- indexedZip f, Just s <- start -> indexed which func s x
    | otherwise -> do
        x' <- expr cx env x
        spine cx env f (x' : args)
  HsPar _ x | nested x -> spine cx env x args
  HsVar _ n -> applyName cx env n args
  _ -> (`app` args) <$> expr cx env (L l e)
  where
    nested (L _ x) = case x of { HsApp {} -> True; HsVar {} -> True; HsPar {} -> True; _ -> False }

    -- R20: `zip [n ..] xs` and `zipWith f [n ..] xs`
    indexedZip (L _ f) = case f of
      HsApp _ (L _ (HsVar _ z)) (L _ (ArithSeq _ _ (From a))) | lib z "zip" -> Just ("zip", Nothing, Just a)
      HsApp _ (L _ (HsApp _ (L _ (HsVar _ z)) g)) (L _ (ArithSeq _ _ (From a))) | lib z "zipWith" -> Just ("zipWith" :: String, Just g, Just a)
      _ -> Nothing
    lib z s = case resolve cx z of { RLib r -> nrOcc r == s; _ -> False }

    indexed _ func start xs = do
      f <- maybe (pure (builtin "Tuple" "pair")) (expr cx env) func
      a <- expr cx env start
      xs' <- expr cx env xs
      let stringy = maybe False (isStringTy (cxProj cx)) (exprType (cxProj cx) (hmHie (cxMod cx)) xs)
      f' <- case a of
        Num "0" -> pure f
        _ -> do
          i <- fresh "i"
          x <- fresh "x"
          pure (Lam [PVar i, PVar x] (app f [Bin "+" (Local i) a, Local x]))
      if stringy then hole Unmapped "R15" "String used as a list: zip" (posOf (locA l)) else
        pure (app (App (builtin "List" "indexedMap") [f', xs']) args)


-- | A name applied to arguments that are already translated: the place where names get their meaning.
applyName :: Cx -> Env -> LocatedN RdrName -> [Exp] -> Tr Exp
applyName cx env n args = case resolve cx n of
  RLocal l -> pure (app (Map.findWithDefault (Local l) (locId l) env) args)
  RNone s -> un "-" ("name without a HIE entry: " ++ s)
  RProj q r
    | Just ts <- Map.lookup q (prFields proj) -> selector q ts
    | Just c <- Map.lookup q (prCons proj) -> construct c (conRef cx q r)
    | Just (inst, poly) <- nameTypes cx n, stringAsList proj poly inst -> un "R15" "String used as a list: argument"
    | otherwise -> pure (app (Var r) args)
  RLib r -> library r
  where
    proj = cxProj cx
    pos = nameAt n
    un r w = hole Unmapped r w pos
    ty = fst <$> nameTypes cx n

    selector (_, f) ts = case [ t | q <- ts, Just t <- [Map.lookup q (prTypes proj)] ] of
      [t] | tiAlias t -> pure $ case args of
              [] -> Acc (fieldName f)
              a : as -> app (Get a (fieldName f)) as
          | [c] <- tiCons t -> do
              x <- fresh "r"
              let con = Ref (homeOf (fst (ciType c))) Nothing (conName cx (fst (ciType c), ciName c))
                  body s = Case s [(PCon con [PVar x], Get (Local x) (fieldName f))]
              case args of
                [] -> (\v -> Lam [PVar v] (body (Local v))) <$> fresh "v"
                a : as -> pure (app (body a) as)
      _ -> un "R3" "selector of a record with several constructors"
    homeOf m = if m == hmName (cxMod cx) then "" else Map.findWithDefault m m (cxModules cx)

    construct c r = case conKind cx c of
      Plain -> pure (app (Var r) args)
      Alias fs | length args == length fs -> pure (Rec (zip fs args))
               | otherwise -> pure (app (Var r) args)
      WithRecord fs -> do
        extra <- forM (drop (length args) fs) fresh
        let b = App (Var r) [Rec (zip fs (args ++ map Local extra))]
        pure (if null extra then b else Lam (map PVar extra) b)

    binary o = case args of
      [a, b] -> Bin o a b
      a : b : as -> app (Bin o a b) as
      _ -> app (Op o) args

    library r = case (nrOcc r, args) of
      (":", _) | stringResult -> un "R15" "String used as a list: (:)"
               | otherwise -> pure (binary "::")
      ("[]", []) | stringResult -> pure (Str "")
                 | otherwise -> pure (Lst [])
      ("()", []) -> pure (Tup [])
      ("Unit", []) -> pure (Tup [])
      ("(,)", [a, b]) -> pure (Tup [a, b])
      ("(,)", _) -> pure (app (builtin "Tuple" "pair") args)
      (s, _) | isInstance r, s `elem` ["==", "/=", "<", ">", "<=", ">=", "&&", "||"] -> pure (binary s)
             | isInstance r, s `elem` ["+", "-", "*"] -> case splitFun <$> ty of
                 Just (a : _, _) | fmap nrOcc (tyHead (expand proj a)) `elem` [Just "Int", Just "Double"] -> pure (binary s)
                                 | otherwise -> hole Pending "R14" ("arithmetic at " ++ showTy a) pos
                 _ -> un "R14" "arithmetic at an unknown type"
      ("++", _) -> pure (binary "++")
      ("<>", _) | stringResult || listResult -> pure (binary "++")
                | otherwise -> hole Pending "R12" ("<> at " ++ maybe "?" (headText . snd . splitFun) ty) pos
      (".", _) -> case args of
        [f, g] -> pure (Bin "<<" f g)
        _ -> pure (app (Op "<<") args)
      ("$", _) -> pure (binary "<|")
      ("$!", _) -> pure (binary "<|")
      ("seq", _ : b : as) -> pure (app b as)
      ("maybe", d : f : m : as) -> (`app` as) <$> elimMaybe d f m
      ("fromMaybe", d : m : as) -> (`app` as) <$> defaultMaybe d m
      ("either", f : g : x : as) -> do
        a <- fresh "err"
        b <- fresh "value"
        pure (app (Case x [ (PCon (builtinRef "Result" "Err") [PVar a], app f [Local a]), (PCon (builtinRef "Result" "Ok") [PVar b], app g [Local b]) ]) as)
      -- too few arguments for the rules above: name the missing ones
      (s, _) | Just n' <- lookup s [("maybe", 3), ("fromMaybe", 2), ("either", 3), ("seq", 2)], length args < n' -> do
        missing <- mapM (const (fresh "v")) [length args + 1 .. n']
        Lam (map PVar missing) <$> applyName cx env n (args ++ map Local missing)
      ("iterate", _) -> un "R20" "iterate"
      ("repeat", _) -> un "R20" "repeat"
      ("cycle", _) -> un "R20" "cycle"
      _ -> tabled r

    isInstance r = maybe False (\m -> take 3 m == "GHC") (nrMod r)
    stringResult = maybe False (isStringTy proj . snd . splitFun) ty
    listResult = maybe False (isListTy proj . snd . splitFun) ty
    headText t = maybe "a variable type" nrOcc (tyHead (expand proj t))

    tabled r = case tableRow cx (if isConName (nrOcc r) then "con" else "value") r ty of
      Just row -> case (rowShape row, args) of
        ("-", _) -> pure (app (Var (libRef row)) args)
        ("flip1", f : as) -> (\g -> app (Var (libRef row)) (g : as)) <$> flipped f
        ("flip1", []) -> un "R12" (nrOcc r ++ " without its arguments")
        (s, _) -> un "-" ("unknown shape " ++ s)
      Nothing
        | not (null (rowsFor (cxTable cx) (if isConName (nrOcc r) then "con" else "value") r)) ->
            if maybe False mentionsString ty then un "R15" ("String used as a list: " ++ nrOcc r) else
              un "R12" (nrOcc r ++ " at " ++ maybe "?" conditionText ty)
        | otherwise -> case pendingRule r of
            Just rule -> hole Pending rule (nrOcc r) pos
            Nothing | primitive r -> un "A2" ("primitive " ++ nrOcc r)
                    | otherwise -> un "-" ("library name " ++ fromMaybe "" (nrMod r) ++ "." ++ nrOcc r)
    mentionsString t = let (as, res) = splitFun t in any (isStringTy proj) (res : as)
    conditionText t = let (as, res) = splitFun t in unwords (map (shortTy proj) (as ++ [res]))

    flipped = \case
      Lam [p, q] b -> pure (Lam [q, p] b)
      f -> do
        x <- fresh "x"
        acc <- fresh "acc"
        pure $ Lam [PVar x, PVar acc] $ case f of
          Op o -> Bin o (Local acc) (Local x)
          _ -> app f [Local acc, Local x]

    -- R21, with R7's condition: the default is evaluated only when Haskell would evaluate it
    elimMaybe d f m
      | harmless d = pure (App (builtin "Maybe" "withDefault") [d, if isBuiltin "identity" f then m else App (builtin "Maybe" "map") [f, m]])
      | otherwise = do
          v <- fresh "value"
          pure (Case m [(PCon (builtinRef "Maybe" "Just") [PVar v], app f [Local v]), (PCon (builtinRef "Maybe" "Nothing") [], d)])
    defaultMaybe d m
      | harmless d = pure (App (builtin "Maybe" "withDefault") [d, m])
      | otherwise = do
          v <- fresh "value"
          pure (Case m [(PCon (builtinRef "Maybe" "Just") [PVar v], Local v), (PCon (builtinRef "Maybe" "Nothing") [], d)])


-- | MagicHash names: Stage A2 confines them to the kernel modules.
primitive :: NameRef -> Bool
primitive r = take 1 (reverse (nrOcc r)) == "#" || maybe False (\m -> take 8 m == "GHC.Prim") (nrMod r)


shortTy :: Project -> Ty -> String
shortTy p t
  | isStringTy p t = "String"
  | otherwise = maybe "_" nrOcc (tyHead (expand p t))


-- | Is a list parameter of the declared type instantiated with Char? Then the argument is a String in Ficus.
stringAsList :: Project -> Ty -> Ty -> Bool
stringAsList p = go
  where
    go poly inst = case (poly, inst) of
      (TyForall _ a, _) -> go a inst
      (TyQual _ a, _) -> go a inst
      (_, TyForall _ b) -> go poly b
      (_, TyQual _ b) -> go poly b
      (TyFun a b, TyFun c d) -> go a c || go b d
      (TyCon c [TyVar _], _) | nrOcc c `elem` ["List", "[]"] -> isStringTy p inst
      (TyCon _ as, TyCon _ bs) | length as == length bs -> or (zipWith go as bs)
      _ -> False


literal :: Cx -> LHsExpr GhcPs -> HsLit GhcPs -> Tr Exp
literal cx e = \case
  HsChar _ c -> pure (Chr c)
  HsString _ s -> stringLiteral cx e (unpackFS s)
  HsInt _ i -> pure (Num (show (il_value i)))
  _ -> hole Unmapped "A2" "primitive literal" (exprAt e)


overLiteral :: Cx -> LHsExpr GhcPs -> OverLitVal -> Tr Exp
overLiteral cx e v = case v of
  HsIntegral i -> case ty of
    Just t | shortTy (cxProj cx) t `elem` ["Int", "Double"] -> pure (Num (show (il_value i)))
           | otherwise -> hole Pending "R14" ("literal at " ++ shortTy (cxProj cx) t) (exprAt e)
    Nothing -> hole Unmapped "R14" "literal of unknown type" (exprAt e)
  HsFractional f -> pure (Num (showRational f))
  HsIsString _ s -> stringLiteral cx e (unpackFS s)
  where
    ty = exprType (cxProj cx) (hmHie (cxMod cx)) e


showRational :: FractionalLit -> String
showRational f = show (fromRational (rationalFromFractionalLit f) :: Double)


-- | Overloaded: a literal at type Name is a String too (decision 7).
stringLiteral :: Cx -> LHsExpr GhcPs -> String -> Tr Exp
stringLiteral cx e s = case exprType (cxProj cx) (hmHie (cxMod cx)) e of
  Nothing -> pure (Str s)
  Just t | isStringTy (cxProj cx) t -> pure (Str s)
         | otherwise -> case shortTy (cxProj cx) t of
             n | n `elem` ["Name", "Utf8"] -> pure (Str s)
               | otherwise -> hole Pending "R13" ("string literal at " ++ n) (exprAt e)



-- PATTERNS


-- | The pattern, what its variables stand for when they are not bound by it, and destructurings for the body.
type PatR = (Pat, Env, [Dec])


patterns :: Cx -> [LPat GhcPs] -> Tr ([Pat], Env, [Dec])
patterns cx ps = do
  rs <- mapM (pattern cx) ps
  pure ([ p | (p, _, _) <- rs ], Map.unions [ s | (_, s, _) <- rs ], concat [ d | (_, _, d) <- rs ])


pattern :: Cx -> LPat GhcPs -> Tr PatR
pattern cx top@(L l pat0) = case pat0 of
  WildPat _ -> ok PWild
  VarPat _ n -> ok (PVar (locOf cx n))
  ParPat _ p -> pattern cx p
  BangPat _ p -> pattern cx p
  SigPat _ p _ -> pattern cx p
  AsPat _ n p -> do
    (p', s, ds) <- pattern cx p
    let x = locOf cx n
    pure $ case p' of
      -- a record alias pattern became a variable: the name of the whole is that variable
      PVar v -> (PVar x, Map.map (substE (Map.singleton (locId v) (Local x))) s, map (substDec v x) ds)
      PWild -> (PVar x, s, ds)
      _ -> (PAs p' x, s, ds)
  ListPat _ ps | isString, not (null ps) -> un "R15" "String used as a list: pattern"
               | isString -> ok (PStr "")
               | otherwise -> many PLst ps
  TuplePat _ ps Boxed | length ps <= 3 -> many PTup ps
                      | otherwise -> mapM_ (pattern cx) ps >> un "R3" ("tuple of " ++ show (length ps))
  ConPat { pat_con = c, pat_args = args } -> case args of
    InfixCon _ _ | occS (unLoc c) == ":" ->
      if isString then un "R15" "String used as a list: pattern" else do
        (ps, s, ds) <- patterns cx (consChain top)
        pure (foldr1 PCons ps, s, ds)
    _ -> constructor c args
  LitPat _ (HsChar _ c) -> ok (PChr c)
  LitPat _ (HsString _ s) -> ok (PStr (unpackFS s))
  LitPat {} -> un "A2" "primitive literal pattern"
  NPat _ (L _ (OverLit _ v)) neg _ -> case v of
    HsIntegral i | maybe False ((`elem` ["Int"]) . shortTy (cxProj cx)) ty || null tys ->
                     ok (PNum (show (if isJust neg then negate (il_value i) else il_value i)))
                 | otherwise -> pending "R14" ("literal pattern at " ++ maybe "?" (shortTy (cxProj cx)) ty)
    HsIsString _ s -> ok (PStr (unpackFS s))
    _ -> un "R14" "fractional literal pattern"
  SplicePat _ (HsQuasiQuote _ n _) -> pending "R13" ("quasiquote [" ++ occS n ++ "| in a pattern")
  ViewPat {} -> un "-" "view pattern"
  LazyPat {} -> un "R7" "lazy pattern"
  _ -> un "A2" "unboxed or splice pattern"
  where
    pos = posOf (locA l)
    ok p = pure (p, Map.empty, [])
    un r w = (\i -> (PHole i, Map.empty, [])) <$> issue Unmapped r w pos
    pending r w = (\i -> (PHole i, Map.empty, [])) <$> issue Pending r w pos
    tys = typesAt (hmHie (cxMod cx)) pos
    ty = case tys of { t : _ -> Just t; _ -> Nothing }
    isString = maybe False (isStringTy (cxProj cx)) ty
    many f ps = (\(qs, s, ds) -> (f qs, s, ds)) <$> patterns cx ps
    substDec v x = \case
      Destr p e -> Destr p (substE (Map.singleton (locId v) (Local x)) e)
      d -> d

    constructor c args = case resolve cx c of
      RProj q r | Just ci <- Map.lookup q (prCons (cxProj cx)) -> do
        let con = conRef cx q r
        case conKind cx ci of
          Plain -> case args of
            PrefixCon _ ps -> many (PCon con) ps
            InfixCon a b -> many (PCon con) [a, b]
            -- `Con {}` matches the constructor whatever its arguments
            RecCon (HsRecFields [] Nothing) -> ok (PCon con (replicate (ciArity ci) PWild))
            RecCon _ -> un "R3" "record pattern on a constructor without fields"
          Alias fs -> fields fs args (\x -> PVar x)
          WithRecord fs -> fields fs args (\x -> PCon con [PVar x])
      RLib r -> case (nrOcc r, args) of
        ("[]", _) -> ok (if isString then PStr "" else PLst [])
        ("()", _) -> ok (PTup [])
        _ | Just row <- tableRow cx "con" r Nothing, PrefixCon _ ps <- args -> many (PCon (libRef row)) ps
          | Just rule <- pendingRule r -> pending rule ("pattern " ++ nrOcc r)
          | otherwise -> un (if primitive r then "A2" else "-") ("library constructor " ++ fromMaybe "" (nrMod r) ++ "." ++ nrOcc r)
      _ -> un "-" ("constructor without a HIE entry (pattern synonym): " ++ occS (unLoc c))

    -- R3: a positional or field pattern on record data names the record; its variables are field selections
    fields fs args wrap = do
      x <- fresh "r"
      let named = case args of
            PrefixCon _ ps -> Just (zip fs ps)
            InfixCon a b -> Just (zip fs [a, b])
            RecCon (HsRecFields bs Nothing) -> Just [ (fieldName (occS (unLoc (foLabel (unLoc (hfbLHS b))))), hfbRHS b) | L _ b <- bs ]
            RecCon _ -> Nothing
      case named of
        Nothing -> un "R3" "record wildcard pattern"
        Just nps -> do
          rs <- forM nps $ \(f, p) -> do
            (p', s, ds) <- pattern cx p
            let sel = Get (Local x) f
            case p' of
              PWild -> pure (Right (s, ds))
              PVar v -> pure (Right (Map.insert (locId v) sel (Map.map (substE (Map.singleton (locId v) sel)) s), map (substSel v sel) ds))
              _ | irrefutable (siblings cx) p' -> pure (Right (s, Destr p' sel : ds))
                | otherwise -> pure (Left (isHole p'))
          case sequence rs of
            Left True -> pure (PHole (Issue Note "R3" "unmapped pattern inside a record" pos), Map.empty, [])
            Left False -> un "R3" "refutable pattern inside a record pattern"
            Right ok' -> pure (if all isWildR ok' && all (\(_, p) -> isWild p) nps then wrapWild wrap x else wrap x, Map.unions (map fst ok'), concatMap snd ok')
    isWildR (s, ds) = Map.null s && null ds
    isWild (L _ p) = case p of { WildPat _ -> True; _ -> False }
    wrapWild wrap x = case wrap x of { PCon c _ -> PCon c [PWild]; _ -> PWild }
    isHole = \case { PHole _ -> True; _ -> False }
    substSel v sel = \case
      Destr p e -> Destr p (substE (Map.singleton (locId v) sel) e)
      d -> d


-- | `a : b : rest` is parsed nested to the left; give its parts in order.
consChain :: LPat GhcPs -> [LPat GhcPs]
consChain p@(L _ q) = case q of
  ConPat { pat_con = c, pat_args = InfixCon a b } | occS (unLoc c) == ":" -> consChain a ++ consChain b
  _ -> [p]



-- CASE, EQUATIONS, GUARDS (R5, R6)


data Alt = Alt { alPats :: [LPat GhcPs], alRhs :: Rhs }


altsOf :: Matches -> [Alt]
altsOf mg = [ Alt (m_pats m) (m_grhss m) | L _ m <- unLoc (mg_alts mg) ]


caseOf :: Cx -> Env -> Exp -> Matches -> Pos -> Tr Exp
caseOf cx env s mg pos = do
  h <- freshId
  case s of
    Local _ -> closeHop pos h =<< alternatives cx env [s] (altsOf mg) h
    _ -> do
      x <- fresh "subject"
      b <- closeHop pos h =<< alternatives cx env [Local x] (altsOf mg) h
      -- the subject needs a name only when it is examined again
      pure $ case b of
        Case (Local y) as | y == x, not (any (Set.member x . locals . snd) as) -> Case s as
        _ | not (x `Set.member` locals b), harmless s -> b
          | otherwise -> letIn [Fun x Nothing [] s] b


-- | Equations of a function. One equation with irrefutable patterns keeps them; otherwise the parameters that some
-- equation examines become the subject of a `case`.
equations :: Cx -> Env -> Matches -> Pos -> Tr ([Pat], Exp)
equations cx env mg pos = case altsOf mg of
  [Alt ps r] -> do
    (ps', sub, decs) <- patterns cx ps
    h <- freshId
    if all (irrefutable (siblings cx)) ps'
      then do
        b <- closeHop pos h =<< rhs cx (Map.union sub env) r h
        pure (ps', letIn decs b)
      else general [Alt ps r]
  as -> general as
  where
    general as = do
      h <- freshId
      let n = maximum (0 : map (length . alPats) as)
      columns <- forM [0 .. n - 1] $ \i -> do
        let ps = map ((!! i) . alPats) as
            vars = [ locOf cx v | L _ (VarPat _ v) <- map strip ps ]
            plain = all (simple . strip) ps
        if plain
          then case vars of
            v : _ -> pure (PVar v, Nothing, Map.fromList [ (locId w, Local v) | w <- vars, w /= v ])
            [] -> pure (PWild, Nothing, Map.empty)
          else do
            p <- fresh ("p" ++ show (i + 1))
            pure (PVar p, Just p, Map.empty)
      let examined = [ i | (i, (_, Just _, _)) <- zip [0 ..] columns ]
          env' = Map.unions (env : [ s | (_, _, s) <- columns ])
          as' = [ Alt (map (alPats a !!) examined) (alRhs a) | a <- as ]
      b <- alternatives cx env' [ Local p | (_, Just p, _) <- columns ] as' h
      b' <- closeHop pos h b
      pure ([ p | (p, _, _) <- columns ], b')
    strip q@(L _ p) = case p of { ParPat _ x -> strip x; BangPat _ x -> strip x; _ -> q }
    simple (L _ p) = case p of { VarPat {} -> True; WildPat {} -> True; _ -> False }


-- | First match wins, with fall through (R6). `h` is where control goes when nothing matches.
alternatives :: Cx -> Env -> [Exp] -> [Alt] -> Int -> Tr Exp
alternatives cx env subjects alts h = do
  arms <- go [] alts
  let rows = map fst arms
      total = not (null arms) && exhaustive sib rows
      arms' = if total then arms else arms ++ [(map (const PWild) subjects, Hop h)]
  pure $ case arms' of
    [(ps, b)] | Just s <- bindAll ps -> substE s b
    _ -> Case (pack subjects) [ (packP ps, b) | (ps, b) <- arms' ]
  where
    sib = siblings cx
    go _ [] = pure []
    go rows (a : rest) = do
      (ps, sub, decs) <- patterns cx (alPats a)
      if not (useful sib rows ps) then go rows rest else do
        k <- freshId
        b <- letIn decs <$> rhs cx (Map.union sub env) (alRhs a) k
        b' <- if usesHop k b then (\fb -> resolveHop k fb b) =<< fallback (ps, sub) rest else pure b
        ((ps, b') :) <$> go (rows ++ [ps]) rest

    -- what runs when every guard of an alternative with patterns `ps` fails
    fallback _ [] = pure (Hop h)
    fallback cur@(ps, _) (a : rest) = do
      (qs, sub, decs) <- patterns cx (alPats a)
      if not (and (zipWith overlap ps qs)) then fallback cur rest else
        case foldM (\s (q, p, subject) -> align subject q p s) Map.empty (zip3 qs ps subjects) of
          Just s -> do
            k <- freshId
            b <- letIn decs <$> rhs cx (Map.unions [s, Map.map (substE s) sub, env]) (alRhs a) k
            if usesHop k b then (\fb -> resolveHop k fb b) =<< fallback cur rest else pure b
          Nothing -> do
            u <- freshId
            -- only alternatives that can still match
            possible <- fmap concat $ forM rest $ \r -> do
              (rs, _, _) <- patterns cx (alPats r)
              pure [ r | and (zipWith overlap ps rs) ]
            e <- alternatives cx env subjects (a : possible) u
            if usesHop u e then closeUnreachable u e else pure e

    closeUnreachable u = \case
      Case s as | (PWild, Hop v) <- last as, v == u, length as > 1, (p, b) <- last (init as), null (patVars p), not (any (usesHop u . snd) (init as)) ->
        pure (Case s (init (init as) ++ [(PWild, b)]))
      e -> do
        x <- hole Unmapped "R6" "fall through to an alternative with other patterns" (altPos alts)
        pure (substHop u x e)

    bindAll ps = Map.unions <$> sequence [ bind s p | (s, p) <- zip subjects ps ]
    bind s = \case
      PWild -> Just Map.empty
      PVar v -> Just (Map.singleton (locId v) s)
      _ -> Nothing


altPos :: [Alt] -> Pos
altPos as = case [ posOf (locA l) | Alt (L l _ : _) _ <- as ] of { p : _ -> p; [] -> (0, 0, 0, 0) }


-- | Elm has no tuple of more than three parts.
pack :: [Exp] -> Exp
pack = \case
  [x] -> x
  xs | length xs <= 3 -> Tup xs
     | otherwise -> Tup [pack (take 3 xs), pack (drop 3 xs)]

packP :: [Pat] -> Pat
packP = \case
  [x] -> x
  xs | all (== PWild) xs -> PWild
     | length xs <= 3 -> PTup xs
     | otherwise -> PTup [packP (take 3 xs), packP (drop 3 xs)]


overlap :: Pat -> Pat -> Bool
overlap a b = case (a, b) of
  (PAs p _, q) -> overlap p q
  (p, PAs q _) -> overlap p q
  (PVar _, _) -> True
  (_, PVar _) -> True
  (PWild, _) -> True
  (_, PWild) -> True
  (PCon r ps, PCon s qs) -> refName r == refName s && refHome r == refHome s && and (zipWith overlap ps qs)
  (PTup ps, PTup qs) -> and (zipWith overlap ps qs)
  (PLst [], PCons _ _) -> False
  (PCons _ _, PLst []) -> False
  (PLst ps, PLst qs) -> length ps == length qs && and (zipWith overlap ps qs)
  (PCons p ps, PCons q qs) -> overlap p q && overlap ps qs
  (PCons p ps, PLst (q : qs)) -> overlap p q && overlap ps (PLst qs)
  (PLst (q : qs), PCons p ps) -> overlap p q && overlap ps (PLst qs)
  (PHole _, _) -> True
  (_, PHole _) -> True
  _ -> a == b


-- | When `later` matches whatever `now` matches: its variables, in terms of the variables of `now`.
align :: Exp -> Pat -> Pat -> Env -> Maybe Env
align subject later now s = case (later, now) of
  (PVar v, _) -> Just (Map.insert (locId v) subject s)
  (PWild, _) -> Just s
  (PAs p v, _) -> align subject p now (Map.insert (locId v) subject s)
  (_, PAs p _) -> align subject later p s
  (PCon r ps, PCon r' qs) | refName r == refName r', refHome r == refHome r' -> parts ps qs
  (PTup ps, PTup qs) | length ps == length qs -> parts ps qs
  (PLst ps, PLst qs) | length ps == length qs -> parts ps qs
  (PCons p ps, PCons q qs) -> parts [p, ps] [q, qs]
  (PNum a, PNum b) | a == b -> Just s
  (PStr a, PStr b) | a == b -> Just s
  (PChr a, PChr b) | a == b -> Just s
  _ -> Nothing
  where
    parts ps qs = foldM (\acc (p, q) -> inner p q acc) s (zip ps qs)
    -- below the top a part has a name only when `now` gave it one
    inner p q acc = case (p, q) of
      (PWild, _) -> Just acc
      (PVar _, PVar w) -> align (Local w) p q acc
      (PVar _, PAs _ w) -> align (Local w) p q acc
      (PVar _, _) -> Nothing
      (PAs _ _, PVar w) -> align (Local w) p q acc
      (PAs _ _, _) -> Nothing
      _ -> align (Tup []) p q acc


rhs :: Cx -> Env -> Rhs -> Int -> Tr Exp
rhs cx env r h = localBinds cx env (grhssLocalBinds r) (\env' -> guardChain cx env' (grhssGRHSs r) h)


guardChain :: Cx -> Env -> [LGRHS GhcPs (LHsExpr GhcPs)] -> Int -> Tr Exp
guardChain cx env gs h = case gs of
  [] -> pure (Hop h)
  L _ (GRHS _ stmts body) : rest -> do
    k <- freshId
    e <- guards env (map unLoc stmts) body k
    if usesHop k e
      then do
        fb <- guardChain cx env rest h
        resolveHop k fb e
      else pure e
  where
    guards en [] body _ = expr cx en body
    guards en (s : ss) body k = case s of
      BodyStmt _ g _ _ -> do
        c <- expr cx en g
        inner <- guards en ss body k
        pure (if isBuiltin "True" c then inner else If c inner (Hop k))
      LetStmt _ bs -> localBinds cx en bs (\en' -> guards en' ss body k)
      BindStmt _ p e -> do
        e' <- expr cx en e
        (p', sub, decs) <- pattern cx p
        inner <- letIn decs <$> guards (Map.union sub en) ss body k
        pure $ case p' of
          PVar v -> letIn [Fun v Nothing [] e'] inner
          _ | irrefutable (siblings cx) p' -> letIn [Destr p' e'] inner
            | otherwise -> Case e' [(p', inner), (PWild, Hop k)]
      _ -> hole Unmapped "R6" "guard statement" (exprAt body)


usesHop :: Int -> Exp -> Bool
usesHop k e = any (== Hop k) (universe e)


substHop :: Int -> Exp -> Exp -> Exp
substHop k new = go
  where go e = case e of { Hop j | j == k -> new; _ -> mapE go e }


-- | Put the fall through code where it is needed: in place, or in a local function when it is used more than once.
resolveHop :: Int -> Exp -> Exp -> Tr Exp
resolveHop k fb e
  | uses <= 1 || size fb <= 4 = pure (substHop k fb e)
  | otherwise = do
      next <- fresh "next"
      pure (Let [Fun next Nothing [PTup []] fb] (substHop k (App (Local next) [Tup []]) e))
  where uses = length (filter (== Hop k) (universe e))


closeHop :: Pos -> Int -> Exp -> Tr Exp
closeHop pos h e
  | usesHop h e = (\x -> substHop h x e) <$> hole Unmapped "R6" "guards fall through with no alternative left" pos
  | otherwise = pure e



-- LET AND WHERE (R7)


localBinds :: Cx -> Env -> HsLocalBinds GhcPs -> (Env -> Tr Exp) -> Tr Exp
localBinds cx env bs body = case bs of
  EmptyLocalBinds _ -> body env
  HsValBinds _ (ValBinds _ binds sigs) -> do
    let sigOf = Map.fromList [ (occS (unLoc n), t) | L _ (TypeSig _ ns t) <- sigs, n <- ns ]
        bindings = toList binds
    -- patterns first: what they bind is visible in every right hand side
    pats <- forM bindings $ \(L _ b) -> case b of
      PatBind { pat_lhs = p } -> Just <$> pattern cx p
      _ -> pure Nothing
    let env' = Map.unions (env : [ s | Just (_, s, _) <- pats ])
    decs <- fmap concat $ forM (zip bindings pats) $ \(L l b, mp) -> case (b, mp) of
      (FunBind { fun_id = n, fun_matches = mg }, _) -> do
        (ps, e) <- equations cx env' mg (nameAt n)
        t <- maybe (pure Nothing) (localSig cx) (Map.lookup (occS (unLoc n)) sigOf)
        pure [Fun (locOf cx n) t ps e]
      (PatBind { pat_rhs = r }, Just (p, _, ds)) -> do
        h <- freshId
        e <- closeHop (posOf (locA l)) h =<< rhs cx env' r h
        case p of
          PVar v -> pure (Fun v Nothing [] e : ds)
          PWild -> pure []
          _ | irrefutable (siblings cx) p -> pure (Destr p e : ds)
            | otherwise -> do
                i <- issue Unmapped "R7" "refutable pattern binding" (posOf (locA l))
                pure (Destr (PHole i) e : ds)
      _ -> (\i -> [Destr (PHole i) (Tup [])]) <$> issue Unmapped "-" "local binding form" (posOf (locA l))
    e <- body env'
    forM_ (knots decs) $ \l -> issue Unmapped "R20" ("recursive value " ++ locBase l) (bindPos bindings)
    let (e', spread) = sinkAll decs e
    forM_ spread $ \l -> note "R7" ("delayed: " ++ locBase l ++ " is needed in some branches only") (bindPos bindings)
    pure e'
  _ -> hole Unmapped "-" "implicit parameters" (0, 0, 0, 0)
  where
    bindPos = \case { L l _ : _ -> posOf (locA l); [] -> (0, 0, 0, 0) }


-- | Local signatures without type variables are kept; with type variables they are dropped, because Elm shares the
-- variables of the enclosing annotation and Haskell does not (R26 will rename them).
localSig :: Cx -> LHsSigWcType GhcPs -> Tr (Maybe Typ)
localSig cx t
  | null vars = Just <$> typ cx Map.empty body
  | otherwise = pure Nothing
  where
    body = sig_body (unLoc (hswc_body t))
    vars = [ () | HsTyVar _ _ n <- foldTree (on (\(x :: HsType GhcPs) -> [x])) body, not (isConName (occS (unLoc n))) ]


-- | Values that need themselves.
knots :: [Dec] -> [Loc]
knots ds = concat [ [ l | Fun l _ [] e <- g, not (isLam e) ] | CyclicSCC g <- stronglyConnComp (graph ds), any value g ]
  where
    value = \case { Fun _ _ [] e -> not (isLam e); Destr _ _ -> True; _ -> False }
    isLam = \case { Lam _ _ -> True; _ -> False }


graph :: [Dec] -> [(Dec, Int, [Int])]
graph ds = [ (d, i, [ j | v <- Set.toList (locals (decBody d)), Just j <- [Map.lookup v owner] ]) | (i, d) <- zip [0 ..] ds ]
  where owner = Map.fromList [ (v, i) | (i, d) <- zip [0 :: Int ..] ds, v <- decVars d ]


letIn :: [Dec] -> Exp -> Exp
letIn ds e = fst (sinkAll ds e)


-- | R7: every value moves into the narrowest branch that uses it, so that it is evaluated when Haskell would. Also
-- returned: values that became a function of () because several branches, but not all, need them.
sinkAll :: [Dec] -> Exp -> (Exp, [Loc])
sinkAll ds body = foldr step (body, []) (stronglyConnComp (graph ds))
  where
    step scc (e, spread) = case scc of
      CyclicSCC g -> (mkLet g e, spread)
      AcyclicSCC d
        | not (uses d e) -> (e, spread)
        | isFunction d || harmless (decBody d) -> (mkLet [d] e, spread)
        | otherwise -> let (e', s) = sink d e in (e', [ l | s, l <- decVars d ] ++ spread)
    isFunction = \case { Fun _ _ (_ : _) _ -> True; Fun _ _ _ (Lam _ _) -> True; _ -> False }


uses :: Dec -> Exp -> Bool
uses d e = not (Set.null (Set.fromList (decVars d) `Set.intersection` locals e))


sink :: Dec -> Exp -> (Exp, Bool)
sink d e = case e of
  If c a b
    | uses d c -> here
    | otherwise -> branches [a, b] (\case { [a', b'] -> If c a' b'; _ -> e })
  Case s as
    | uses d s -> here
    | otherwise -> branches (map snd as) (\bs -> Case s (zip (map fst as) bs))
  Let ds b
    | any (uses d . wrap) ds -> here
    | otherwise -> let (b', s) = sink d b in (mkLet ds b', s)
  _ -> here
  where
    here = (mkLet [d] e, False)
    wrap x = Let [x] (Tup [])
    branches bs rebuild
      | all (certain d) bs = here
      -- one branch, or small enough to repeat: then it is evaluated exactly where it is used
      | length (filter (uses d) bs) == 1 || size (decBody d) <= 12 =
          let rs = [ if uses d b then sink d b else (b, False) | b <- bs ] in (rebuild (map fst rs), any snd rs)
      -- too large to repeat: the computation is named once, and evaluated in each branch that needs it
      | otherwise = case decVars d of
          v : _ ->
            let delayed = Loc (negate (locId v) - 5000000000000) (locBase v ++ "Delayed")
                now = App (Local delayed) [Tup []]
                d' = case d of { Fun l t ps _ -> Fun l t ps now; Destr p _ -> Destr p now }
            in (mkLet [Fun delayed Nothing [PTup []] (decBody d)] (fst (sink d' e)), True)
          [] -> here


-- | Is the value needed whatever branch is taken?
certain :: Dec -> Exp -> Bool
certain d = \case
  If c a b -> uses d c || (certain d a && certain d b)
  Case s as -> uses d s || all (certain d . snd) as
  Let ds b -> or [ uses d (decBody x) | x <- ds, isValue x ] || certain d b
  e -> uses d e
  where isValue = \case { Fun _ _ (_ : _) _ -> False; Fun _ _ _ (Lam _ _) -> False; _ -> True }


mkLet :: [Dec] -> Exp -> Exp
mkLet ds = \case
  Let es b -> Let (ds ++ es) b
  e -> Let ds e



-- LIST COMPREHENSIONS (R20)


listComp :: Cx -> Env -> [ExprLStmt GhcPs] -> Pos -> Tr Exp
listComp cx env stmts pos
  | stringy = probeStmts cx env stmts >> hole Unmapped "R15" "String used as a list: comprehension" pos
  | otherwise = go env (map unLoc stmts)
  where
    ty = exprType (cxProj cx) (hmHie (cxMod cx))
    stringy = or ([ maybe False (isStringTy (cxProj cx)) (ty e) | L _ (BindStmt _ _ e) <- stmts ]
      ++ [ maybe False (isCharTy (cxProj cx)) (ty e) | L _ (LastStmt _ e _ _) <- stmts ])

    go en = \case
      [LastStmt _ e _ _] -> (\x -> Lst [x]) <$> expr cx en e
      BodyStmt _ g _ _ : ss -> (\c e -> If c e (Lst [])) <$> expr cx en g <*> go en ss
      LetStmt _ bs : ss -> localBinds cx en bs (\en' -> go en' ss)
      BindStmt _ p xs : ss -> do
        xs' <- expr cx en xs
        (p', sub, decs) <- pattern cx p
        let en' = Map.union sub en
            (simple, rest) = break isBind ss
            total = irrefutable (siblings cx) p'
        if not (null rest)
          then do
            b <- letIn decs <$> go en' ss
            f <- function p' total b (Lst [])
            pure (App (builtin "List" "concatMap") [f, xs'])
          else if total && not (any isGuard simple)
            then do
              b <- letIn decs <$> final en' id simple
              pure (if b == asVar p' then xs' else App (builtin "List" "map") [Lam [p'] b, xs'])
            else do
              b <- letIn decs <$> final en' (\e -> App (builtin "Maybe" "Just") [e]) simple
              f <- function p' total b (builtin "Maybe" "Nothing")
              pure (App (builtin "List" "filterMap") [f, xs'])
      _ -> hole Unmapped "R20" "list comprehension statement" pos

    final en wrap = \case
      [LastStmt _ e _ _] -> wrap <$> expr cx en e
      BodyStmt _ g _ _ : ss -> (\c e -> If c e (builtin "Maybe" "Nothing")) <$> expr cx en g <*> final en wrap ss
      LetStmt _ bs : ss -> localBinds cx en bs (\en' -> final en' wrap ss)
      _ -> hole Unmapped "R20" "list comprehension statement" pos

    function p total b other
      | total = pure (Lam [p] b)
      | otherwise = (\x -> Lam [PVar x] (Case (Local x) [(p, b), (PWild, other)])) <$> fresh "x"
    isBind = \case { BindStmt {} -> True; ParStmt {} -> True; _ -> False }
    isGuard = \case { BodyStmt {} -> True; _ -> False }
    asVar = \case { PVar v -> Local v; _ -> Hop 0 }


-- | Visit the statements of a block that cannot be translated, for the issues inside.
probeStmts :: Cx -> Env -> [ExprLStmt GhcPs] -> Tr ()
probeStmts cx env = \case
  [] -> pure ()
  L _ s : ss -> case s of
    LastStmt _ e _ _ -> () <$ expr cx env e
    BodyStmt _ e _ _ -> expr cx env e >> probeStmts cx env ss
    BindStmt _ p e -> do
      _ <- expr cx env e
      (_, sub, _) <- pattern cx p
      probeStmts cx (Map.union sub env) ss
    LetStmt _ bs -> () <$ localBinds cx env bs (\env' -> Tup [] <$ probeStmts cx env' ss)
    _ -> () <$ hole Unmapped "R9" "do statement form" (0, 0, 0, 0)



-- TYPES


typ :: Cx -> Map.Map String String -> LHsType GhcPs -> Tr Typ
typ cx vars top@(L l t0) = case t0 of
  HsTyVar {} -> applied top []
  HsAppTy {} -> applied top []
  HsFunTy _ _ a b -> TFun <$> typ cx vars a <*> typ cx vars b
  HsListTy _ a | isCharTy (cxProj cx) (hsTy (cxMod cx) (unLoc a)) -> pure (TCon (builtinRef "String" "String") [])
               | otherwise -> (\x -> TCon (builtinRef "List" "List") [x]) <$> typ cx vars a
  HsTupleTy _ _ as | length as <= 3 -> TTup <$> mapM (typ cx vars) as
                   | otherwise -> mapM_ (typ cx vars) as >> un "R3" ("tuple of " ++ show (length as))
  HsParTy _ a -> typ cx vars a
  HsBangTy _ _ a -> typ cx vars a
  HsDocTy _ a _ -> typ cx vars a
  HsForAllTy {} -> un "R18" "rank 2 type"
  HsQualTy {} -> un "R18" "nested context"
  HsKindSig _ a _ -> typ cx vars a
  _ -> un "R18" "type form"
  where
    pos = posOf (locA l)
    un r w = THole <$> issue Unmapped r w pos
    applied (L lh h) args = case h of
      HsAppTy _ f a -> applied f (a : args)
      HsParTy _ f -> applied f args
      HsTyVar _ _ n
        | not (isConName s) && s /= "()" -> if null args then pure (TVar (Map.findWithDefault (mangle s) s vars)) else
            mapM_ (typ cx vars) args >> un "R18" "type variable applied to a type"
        | otherwise -> case resolve cx n of
            RProj q r
              | Just need <- arityOf q, length args < need -> mapM_ (typ cx vars) args >> un "R18" "partially applied type"
              | Just need <- arityOf q, length args > need -> mapM_ (typ cx vars) args >> un "R18" "synonym with more arguments than parameters (eta reduced)"
              | otherwise -> TCon r { refName = typeName cx q } <$> mapM (typ cx vars) args
            RLib r -> library r args
            _ -> un "-" ("type without a HIE entry: " ++ s)
        where s = occS (unLoc n)
      HsListTy {} -> mapM_ (typ cx vars) args >> typ cx vars (L lh h)
      _ -> un "R18" "applied type form"
    arityOf q = case (Map.lookup q (prTypes (cxProj cx)), Map.lookup q (prSyns (cxProj cx))) of
      (Just t, _) -> Just (length (tiVars t))
      (_, Just (vs, _)) -> Just (length vs)
      _ -> Nothing
    library r args = do
      as <- mapM (typ cx vars) args
      case rowsFor (cxTable cx) "type" r of
        row : _ -> pure (TCon (libRef row) as)
        [] | nrOcc r `elem` ["Unit", "()"] -> pure (TTup [])
           | Just rule <- pendingRule r -> THole <$> issue Pending rule ("type " ++ nrOcc r) pos
           | primitive r -> un "A2" ("primitive type " ++ nrOcc r)
           | otherwise -> un "-" ("library type " ++ fromMaybe "" (nrMod r) ++ "." ++ nrOcc r)


-- | A top level signature. `Ord a` renames the variable to `comparable` (the user's form); `Eq` and `Show` disappear;
-- any other class is a hole, which stands for the whole type.
signature :: Cx -> LHsSigType GhcPs -> Tr Typ
signature cx (L _ s) = go [] (sig_body s)
  where
    go ctx t = case unLoc t of
      HsForAllTy _ _ b -> go ctx b
      HsQualTy _ c b -> go (ctx ++ unLoc c) b
      _ -> do
        bad <- fmap concat $ forM ctx $ \c -> case constraint c of
          Just (k, _) | k `elem` ["Eq", "Ord", "Show"] -> pure []
          Just (k, _) -> (: []) <$> issue Unmapped "R18" ("constraint " ++ k) (posOf (locA (getLoc c)))
          Nothing -> (: []) <$> issue Unmapped "R18" "constraint form" (posOf (locA (getLoc c)))
        let ords = Set.toList (Set.fromList [ v | c <- ctx, Just ("Ord", v) <- [constraint c] ])
            vars = Map.fromList (zip ords ("comparable" : [ "comparable" ++ show i | i <- [1 :: Int ..] ]))
        t' <- typ cx vars t
        pure (case bad of { i : _ -> THole i; [] -> t' })
    constraint (L _ c) = case c of
      HsAppTy _ (L _ (HsTyVar _ _ k)) (L _ (HsTyVar _ _ v)) -> Just (occS (unLoc k), occS (unLoc v))
      HsParTy _ x -> constraint x
      _ -> Nothing



-- DECLARATIONS


-- | A translated declaration and where it starts and ends in the source.
data Emitted = Emitted { emTop :: Top, emIssues :: [Issue], emPos :: Pos }


issuesOf :: [Emitted] -> [Issue]
issuesOf = concatMap emIssues


translateDecls :: Cx -> [Emitted]
translateDecls cx = concatMap one decls
  where
    decls = hsmodDecls (hmAst (cxMod cx))
    m = hmName (cxMod cx)
    sigs = Map.fromList [ (occS (unLoc n), hswc_body t) | L _ (SigD _ (TypeSig _ ns t)) <- decls, n <- ns ]

    one (L l d) =
      let (tops, st) = runState (declaration d) (St (-1) Set.empty)
      in [ Emitted t (Set.toList (stIssues st)) pos | t <- tops ]
      where
        pos = posOf (locA l)
        un r w = (\i -> [TopHole i]) <$> issue Unmapped r w pos

        declaration = \case
          TyClD _ dd@DataDecl {} -> dataDecl dd
          TyClD _ SynDecl { tcdLName = n, tcdTyVars = vs, tcdRhs = t } -> do
            t' <- typ cx Map.empty t
            pure [TopAlias (typeName cx (m, occS (unLoc n))) (tyVars vs) t']
          TyClD _ ClassDecl { tcdLName = n } -> un "R18" ("class " ++ occS (unLoc n))
          TyClD _ _ -> un "R18" "type family"
          ValD _ FunBind { fun_id = n, fun_matches = mg } -> do
            (ps, e) <- equations cx Map.empty mg (nameAt n)
            t <- maybe (pure Nothing) (fmap Just . signature cx) (Map.lookup (occS (unLoc n)) sigs)
            pure [TopFun (topName (cxProj cx) m (occS (unLoc n))) t ps e]
          ValD _ PatBind {} -> un "R7" "top level pattern binding"
          ValD _ _ -> un "-" "pattern synonym"
          InstD _ (ClsInstD _ i) -> instanceDecl i
          InstD _ _ -> un "R18" "family instance"
          DerivD {} -> un "R17" "standalone deriving"
          ForD {} -> un "A2" "foreign declaration"
          SpliceD {} -> un "R13" "top level splice"
          SigD {} -> pure []
          KindSigD {} -> pure []
          _ -> un "-" "declaration form"

        dataDecl dd = do
          let defn = tcdDataDefn dd
              n = occS (unLoc (tcdLName dd))
              name = typeName cx (m, n)
              vs = tyVars (tcdTyVars dd)
              cons = toList (dd_cons defn)
              isAlias = maybe False tiAlias (Map.lookup (m, n) (prTypes (cxProj cx)))
              classes = [ c | HsTyVar _ _ c' <- map unLoc (derivedClasses defn), let c = occS (unLoc c') ]
          forM_ classes $ \c -> case c of
            "Eq" -> pure ()
            "Ord" | isAlias -> () <$ issue Unmapped "R17" "Ord on record data (a record alias has no members)" pos
                  | otherwise -> pure ()
            "Show" -> note "R16" "deriving Show dropped" pos
            _ -> () <$ issue Unmapped "R17" ("deriving " ++ c) pos
          case cons of
            [L _ ConDeclH98 { con_args = RecCon (L _ fs) }] | isAlias -> do
              ts <- recordFields fs
              pure [TopAlias name vs (TRec ts)]
            _ -> do
              cs <- forM cons $ \(L lc c) -> case c of
                ConDeclH98 { con_name = cn, con_args = as, con_ex_tvs = ex, con_mb_cxt = cxt }
                  | not (null ex) || isJust cxt -> (\i -> (occS (unLoc cn), [THole i])) <$> issue Unmapped "R18" "existential constructor" (posOf (locA lc))
                  | RecCon (L _ fs) <- as -> (\ts -> (conName cx (m, occS (unLoc cn)), [TRec ts])) <$> recordFields fs
                  | otherwise -> (,) (conName cx (m, occS (unLoc cn))) <$> mapM (typ cx Map.empty) (conArgs as)
                _ -> (\i -> ("T5_UNMAPPED", [THole i])) <$> issue Unmapped "R18" "GADT constructor" (posOf (locA lc))
              members <- fmap concat $ sequence
                [ ordMember name vs b | L _ (InstD _ (ClsInstD _ i)) <- decls, Just (c, t) <- [instHead i], c == "Ord", t == n, L _ b <- toList (cid_binds i) ]
              -- a data type without constructors (a phantom tag) has no Elm form: one constructor that cannot be applied
              let cs' = if null cs then [(name, [TCon (builtinRef "Basics" "Never") []])] else cs
              pure [TopType name vs cs' [ "compare" | "Ord" `elem` classes ] members]

        recordFields fs = fmap concat $ forM fs $ \(L _ f) -> do
          t <- typ cx Map.empty (cd_fld_type f)
          pure [ (fieldName (occS (unLoc (foLabel (unLoc n)))), t) | n <- cd_fld_names f ]

        -- R17: a hand written `compare` becomes the member
        ordMember name vs b = case b of
          FunBind { fun_id = n, fun_matches = mg } | occS (unLoc n) == "compare" -> do
            (ps, e) <- equations cx Map.empty mg (nameAt n)
            let self = TCon (Ref "" Nothing name) (map TVar vs)
            pure [Member "compare" (TFun self (TFun self (TCon (builtinRef "Basics" "Order") []))) ps e]
          _ -> [] <$ issue Unmapped "R17" "Ord instance with other methods than compare" pos

        instanceDecl i = case instHead i of
          Just ("Ord", t) | Just ti <- Map.lookup (m, t) (prTypes (cxProj cx)), not (tiAlias ti) -> pure []
                          | otherwise -> probeMethods i >> un "R17" "Ord instance away from its type"
          Just ("Eq", _) -> probeMethods i >> un "R17" "hand written Eq instance"
          Just ("Show", _) -> probeMethods i >> pend "R16" "Show instance"
          Just (c, _) | c `elem` ["Functor", "Applicative", "Monad"] -> probeMethods i >> pend "R25" ("instance " ++ c)
                      | otherwise -> probeMethods i >> un "R25" ("instance " ++ c)
          Nothing -> un "R25" "instance form"
        pend r w = (\i -> [TopHole i]) <$> issue Pending r w pos
        probeMethods i = forM_ (toList (cid_binds i)) $ \(L _ b) -> case b of
          FunBind { fun_id = n, fun_matches = mg } -> () <$ equations cx Map.empty mg (nameAt n)
          _ -> pure ()

    tyVars :: LHsQTyVars GhcPs -> [String]
    tyVars vs = [ case unLoc v of { UserTyVar _ _ n -> mangle (occS (unLoc n)); KindedTyVar _ _ n _ -> mangle (occS (unLoc n)) } | v <- hsQTvExplicit vs ]
    instHead i = go (sig_body (unLoc (cid_poly_ty i)))
      where
        go (L _ t) = case t of
          HsQualTy _ _ b -> go b
          HsParTy _ b -> go b
          HsForAllTy _ _ b -> go b
          HsAppTy _ (L _ (HsTyVar _ _ c)) a -> Just (occS (unLoc c), headOf a)
          _ -> Nothing
        headOf (L _ t) = case t of
          HsTyVar _ _ n -> occS (unLoc n)
          HsAppTy _ f _ -> headOf f
          HsParTy _ b -> headOf b
          _ -> "?"

