{-# LANGUAGE LambdaCase #-}
-- | The rules (docs/T5-TRANSLATOR-DESIGN.md section 3, in the forms of section 9.3). Implemented: R1-R22, R25 and the
-- primitive arithmetic, IO (R13: names, keywords, crashes; R23 as another monad, with T5.InIO); docs/T5-SKEL-NOTES.md has the decided forms.
-- Whatever no implemented rule covers becomes a 'Hole' with the rule that would cover it; nothing is guessed.
module T5.Translate (Cx(..), Gen(..), translateDecls, genericParams, derivedDecls, traverseKey, typeName, conName, refIn, Emitted(..), issuesOf, siblings) where

import Control.Monad (forM, forM_)
import Control.Monad.State.Strict (State, get, modify', put, runState)
import Data.Char (ord)
import Data.Foldable (toList)
import qualified Data.Map.Strict as Map
import Data.List (nub, sort)
import Data.Maybe (fromMaybe, isJust, listToMaybe, mapMaybe)
import qualified Data.Set as Set

import GHC.Data.FastString (unpackFS)
import GHC.Hs hiding (Pat, PatSyn)
import GHC.Types.Basic (Boxity(..))
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (RdrName(..), rdrNameOcc)
import GHC.Types.SourceText (IntegralLit(..), FractionalLit, rationalFromFractionalLit)
import GHC.Types.SrcLoc

import T5.Embedded
import T5.Exhaust
import T5.Fmn
import T5.Fixity
import T5.Front
import T5.Generic
import T5.InIO
import T5.Match
import T5.Monads
import T5.Names
import T5.Numbers
import T5.Project
import T5.Shows
import T5.Sink
import T5.Types


data Cx = Cx
  { cxProj :: Project
  , cxMod :: HMod
  , cxTable :: Table
  , cxModules :: Map.Map String String        -- ^ Haskell module -> Firmiana module
  , cxHome :: String
      -- ^ the module that is written. Not 'cxMod' inside a pattern synonym of another module, whose names are looked up there
  , cxAliases :: Map.Map String String        -- ^ Haskell module -> how the written module calls it
  , cxRecursive :: Set.Set String             -- ^ functions of this module that call themselves, directly or not
  , cxGenerics :: Map.Map QName (Either String [(String, Ty)])
      -- ^ R18: the parameters that stand for class functions: method and type, in the order in which they are passed
  , cxGen :: Maybe Gen                        -- ^ inside such a function
  }


-- | The function being translated is generic in a functor, monad or monoid: the variables.
data Gen = Gen { gnSelf :: QName, gnVars :: [String] }


-- | What replaces a local: record patterns on aliases bind their variables to field selections (R3).
type Env = Map.Map Int Exp


data St = St
  { stFresh :: Int
  , stIssues :: Set.Set Issue
  , stParams :: [(String, Ty, Loc)]      -- ^ R18: class functions used, last one first
  }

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


-- | The Firmiana module of a project module, as the home of a reference.
homeOf :: Cx -> String -> String
homeOf cx m = if m == cxHome cx then "" else Map.findWithDefault m m (cxModules cx)


-- | A reference that the source does not write: through the import's alias, or the whole module name.
refIn :: Cx -> String -> String -> Ref
refIn cx m n = Ref (homeOf cx m) (if m == cxHome cx then Nothing else Just (Map.findWithDefault (homeOf cx m) m (cxAliases cx))) n


data Res = RLocal Loc | RProj QName Ref | RLib NameRef | RNone String


resolve :: Cx -> LocatedN RdrName -> Res
resolve cx n =
  case identAt (hmHie (cxMod cx)) (nameAt n) s of
    Just i -> case idName i of
      r | Just m <- nrMod r -> case Map.lookup m (cxModules cx) of
            Just _ | cxHome cx == hmName (cxMod cx) -> RProj (m, s) (Ref (homeOf cx m) qual (topName (cxProj cx) m s))
                   | otherwise -> RProj (m, s) (refIn cx m (topName (cxProj cx) m s))
            Nothing -> RLib r
        | otherwise -> RLocal (Loc (nrKey r) s)
    Nothing -> RNone s
  where
    s = occS (unLoc n)
    qual = case unLoc n of
      Qual m _ -> Just (moduleNameString m)
      -- the default imports expose a name like this: Elm calls the use ambiguous
      _ | Just (NameRef (Just m) _ _) <- idName <$> identAt (hmHie (cxMod cx)) (nameAt n) s, homeOf cx m /= "", s `Set.member` exposedByDefault -> Just (homeOf cx m)
        | otherwise -> Nothing


-- | The instantiated type of a name occurrence, and its declared type.
nameTypes :: Cx -> LocatedN RdrName -> Maybe (Ty, Ty)
nameTypes cx n = case typesAt (hmHie (cxMod cx)) (nameAt n) of
  ts@(t : _) -> Just (t, last ts)
  [] -> (\t -> (t, t)) <$> (idTy =<< identAt (hmHie (cxMod cx)) (nameAt n) (occS (unLoc n)))


-- | A table row whose conditions hold for the instantiated type.
tableRow :: Cx -> String -> NameRef -> Maybe Ty -> Maybe Row
tableRow = tableRowWhen False


-- | With `loose`, a String meets a condition that asks for a List: it is converted at the call.
tableRowWhen :: Bool -> Cx -> String -> NameRef -> Maybe Ty -> Maybe Row
tableRowWhen loose cx kind n ty = case filter (all holds . rowConds) (rowsFor (cxTable cx) kind n) of
  r : _ -> Just r
  [] -> Nothing
  where
    holds (Cond place want) = case splitAll <$> ty of
      Nothing -> False
      Just (as, r) -> case place of
        Result -> is want r
        Argument i -> case drop (i - 1) as of { a : _ -> is want a; [] -> False }
        Exception -> maybe False (is want) (exceptionOf (cxProj cx) =<< ty)
    -- a function type's result may be a synonym for another function type; the conditions only look at real arrows
    splitAll = splitFun
    is want t
      | isStringTy (cxProj cx) t = want == "String" || (loose && want == "List")
      | otherwise = case containerOf (cxProj cx) t of
          CMap -> want == "Map"
          CSet -> want == "Set"
          _ -> case tyHead (expand (cxProj cx) t) of
            -- a type of the project with the same name (its own List, Map) is another type
            Just c | Just q <- qname c, Map.member q (prTypes (cxProj cx)) -> False
                   | otherwise -> nrOcc c == want
            Nothing -> False


libRef :: Row -> Ref
libRef r = let (m, n) = rowFirmiana r in Ref m (if defaultExposed m n then Nothing else Just m) n


builtin :: String -> String -> Exp
builtin m n = Var (builtinRef m n)


builtinRef :: String -> String -> Ref
builtinRef m n = Ref m (if defaultExposed m n then Nothing else Just m) n


isBuiltin :: String -> Exp -> Bool
isBuiltin n = \case { Var (Ref m _ s) -> m `elem` ["Basics", "Maybe", "Result"] && s == n; _ -> False }


siblings :: Cx -> Siblings
siblings cx r
  | refHome r `elem` ["Basics", "Maybe", "Result", "T5.IO", "Kernel.Doc", "Kernel.Ansi", "T5.Graph", "T5.Seq", "Kernel.Http"] = Map.lookup (refName r) builtins
  | otherwise = Map.lookup (refHome r, refName r) project
  where
    b m ns = [ (n, [ (Ref m Nothing k, a) | (k, a) <- ns ]) | (n, _) <- ns ]
    builtins = Map.fromList (b "Basics" [("True", 0), ("False", 0)] ++ b "Basics" [("LT", 0), ("EQ", 0), ("GT", 0)]
      ++ b "Maybe" [("Just", 1), ("Nothing", 0)] ++ b "Result" [("Ok", 1), ("Err", 1)] ++ b "T5.IO" [("ExitSuccess", 0), ("ExitFailure", 1)]
      ++ b "T5.Graph" [("AcyclicSCC", 1), ("CyclicSCC", 1)] ++ b "T5.Graph" [("Node", 2)] ++ b "T5.Seq" [("EmptyL", 0), ("First", 2)]
      ++ b "Kernel.Http" [("Status", 2)] ++ b "Kernel.Http" [("StatusCodeException", 2), ("TooManyRedirects", 1), ("OtherException", 1)]
      ++ b "Kernel.Doc" [("SFail", 0), ("SEmpty", 0), ("SChar", 2), ("SText", 3), ("SLine", 2), ("SSGR", 2)]
      ++ concatMap (b "Kernel.Ansi")
          [ [ ("Reset", 0), ("SetConsoleIntensity", 1), ("SetItalicized", 1), ("SetUnderlining", 1), ("SetBlinkSpeed", 1), ("SetVisible", 1)
            , ("SetSwapForegroundBackground", 1), ("SetColor", 3), ("SetRGBColor", 2), ("SetPaletteColor", 2), ("SetDefaultColor", 1) ]
          , [("Foreground", 0), ("Background", 0)], [("Dull", 0), ("Vivid", 0)]
          , [ (k, 0) | k <- ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"] ]
          , [("BoldIntensity", 0), ("FaintIntensity", 0), ("NormalIntensity", 0)], [("SingleUnderline", 0), ("DoubleUnderline", 0), ("NoUnderline", 0)]
          , [("SlowBlink", 0), ("RapidBlink", 0), ("NoBlink", 0)] ])
    project = Map.fromList
      [ ((homeOf cx m, conName cx (m, ciName c)), [ (Ref (homeOf cx m) Nothing (conName cx (m, ciName k)), firmianaArity k) | k <- tiCons t ])
      | ((m, _), t) <- Map.toList (prTypes (cxProj cx)), Map.member m (cxModules cx), c <- tiCons t ]
    firmianaArity k = if isJust (ciFields k) then 1 else ciArity k


-- | A constructor's or type's name, after the table's renames.
conName, typeName :: Cx -> QName -> String
conName cx (m, n) = renamed cx "con" m n
typeName cx (m, n) = renamed cx "type" m n

renamed :: Cx -> String -> String -> String -> String
renamed cx kind m n = case rowsFor (cxTable cx) kind (NameRef (Just m) n 0) of
  r : _ -> snd (rowFirmiana r)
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
  ExplicitTuple _ as Unboxed
    | or [ maybe False stateToken (typeOf x) | Present _ x <- as ] -> probes [ x | Present _ x <- as ] >> un "A2" "unboxed tuple with State#"
    | otherwise -> tuple as
  ExplicitList _ xs
    | Just t <- typeOf top, isStringTy (cxProj cx) t -> characters <$> mapM (expr cx env) xs
    | otherwise -> Lst <$> mapM (expr cx env) xs
  ArithSeq _ _ info -> arith info
  HsDo _ ListComp ss -> listComp cx env (unLoc ss) pos
  HsDo _ _ ss -> doBlock cx env (unLoc ss) pos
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
  HsUntypedSplice _ (HsQuasiQuote _ n (L _ text)) -> case occS n of
    "ascii" | m : _ <- quoterHomes (cxMod cx) n -> pure (App (Var (refIn cx m "ascii")) [Str (unpackFS text)])
            | otherwise -> un "R13" "ascii of an unknown module"
    "keyword" -> pure (App (Var (Ref "Kernel.Keyword" (Just "Kernel.Keyword") "keyword")) [Str (unpackFS text)])
    q | q `elem` ["b", "builder", "fsm", "table"] -> pure (App (Var (refIn cx "Literals" q)) [Str (unpackFS text)])
      | otherwise -> hole Pending "R13" ("quasiquote [" ++ q ++ "|") pos
  -- `$(Crash.crash 'name)`, `$(Map.require 'name)`: a function that knows its place
  HsUntypedSplice _ (HsUntypedSpliceExpr _ x)
    | Just (mt, p : ps) <- embeddedFiles x -> pure (foldl (Bin "++") (embedded (embeddedName mt p)) (map (embedded . embeddedName mt) ps))
    | Just v <- buildValue x -> pure (embedded (embeddedName False v))
    | HsApp _ f (L _ (HsUntypedBracket _ (VarBr _ _ n))) <- unLoc (bare x), (line, _, _, _) <- pos ->
        let here = [Str (hmName (cxMod cx) ++ "." ++ occS (unLoc n)), Num (show line)]
            lib m k = Var (Ref m (Just m) k)
        in case headName f of
          "Crash.crash" -> pure (App (lib "T5.Crash" "crash") here)
          "Crash.blank" -> pure (App (lib "T5.Crash" "crash") (here ++ [Str "blank"]))
          "Map.require" -> pure (App (lib "T5.Map" "require") here)
          "Crash.crashIO" -> pure (App (lib "T5.IO" "crash") here)
          w -> un "R13" ("splice of " ++ w)
    | otherwise -> un "R13" ("splice of " ++ headName x)
  HsAppType _ x _ -> probes [x] >> un "R18" "type application"
  _ -> un "-" (constructorName e)
  where
    embedded k = Var (Ref "Embedded" (Just "Embedded") k)
    pos = posOf (locA l)
    un = \r w -> hole Unmapped r w pos
    bare y = case y of { L _ (HsPar _ z) -> bare z; _ -> y }
    probes = mapM_ (expr cx env)
    typeOf = exprType (cxProj cx) (hmHie (cxMod cx))
    stateToken t = fmap nrOcc (tyHead t) == Just "State#"
    characters = \case
      [] -> Str ""
      [x] -> App (builtin "String" "fromChar") [x]
      xs -> App (builtin "String" "fromList") [Lst xs]

    lambda m = do
      (ps, sub, decs) <- patterns cx (m_pats m)
      if all (irrefutable (siblings cx)) ps
        then do
          h <- freshId
          b <- rhs cx (Map.union sub env) (m_grhss m) h
          Lam ps . letIn decs <$> closeHop pos h b
        else un "R5" "refutable pattern in a lambda"

    tuple as = do
      parts <- forM as $ \case
        Present _ x -> (,) [] <$> expr cx env x
        Missing _ -> (\v -> ([PVar v], Local v)) <$> fresh "v"
      let ps = concatMap fst parts
      pure (if null ps then tupE (map snd parts) else Lam ps (tupE (map snd parts)))

    isName s x = case unLoc (bare x) of { HsVar _ n | RLib r <- resolve cx n -> nrOcc r == s; _ -> False }
    enumeration t = case expand (cxProj cx) t of
      TyCon c [] | Just q <- qname c, Just ti <- Map.lookup q (prTypes (cxProj cx)), all ((== 0) . ciArity) (tiCons ti) ->
        Just [ Var (refIn cx (fst q) (conName cx (fst q, ciName k))) | k <- tiCons ti ]
      _ -> Nothing

    arith = \case
      FromTo a b | Just t <- typeOf a -> case numType (cxProj cx) t of
                     Just NInt -> range <$> expr cx env a <*> expr cx env b
                     Just n@(NSized _) | Just to <- conversion n NInt, Just back <- conversion NInt n ->
                       (\x y -> App (builtin "List" "map") [composed back, range (number' to x) (number' to y)]) <$> expr cx env a <*> expr cx env b
                     _ | isCharTy (cxProj cx) t ->
                           (\x y -> fromChars (App (builtin "List" "map") [builtin "Char" "fromCode", range (App (builtin "Char" "toCode") [x]) (App (builtin "Char" "toCode") [y])])) <$> expr cx env a <*> expr cx env b
                       -- `[minBound ..]`, `[minBound .. maxBound]`: all constructors
                       | isName "minBound" a, isName "maxBound" b, Just cs <- enumeration t -> pure (Lst cs)
                       | otherwise -> probes [a, b] >> un "R20" ("range at " ++ shortTy (cxProj cx) t)
                 | otherwise -> probes [a, b] >> un "R20" "range of unknown type"
      From a | Just t <- typeOf a, numType (cxProj cx) t == Just NInt -> infinite pos "infinite range" "from" <$> expr cx env a
             | Just t <- typeOf a, Just x@(NSized _) <- numType (cxProj cx) t, Just to <- conversion x NInt, Just back <- conversion NInt x ->
                 (\v -> App (builtin "List" "map") [composed back, infinite pos "infinite range" "from" (number' to v)]) <$> expr cx env a
             | Just t <- typeOf a, isName "minBound" a, Just cs <- enumeration t -> pure (Lst cs)
             | otherwise -> probes [a] >> un "R20" "infinite range"
      FromThen a b -> probes [a, b] >> un "R20" "infinite range with a step"
      FromThenTo a b c
        | Just t <- typeOf a, numType (cxProj cx) t == Just NInt ->
            (\x y z -> App (Var (Ref "T5.List" (Just "T5.List") "steps")) [x, y, z]) <$> expr cx env a <*> expr cx env b <*> expr cx env c
        | otherwise -> probes [a, b, c] >> un "R20" "range with a step at another type than Int"
    range x y = App (builtin "List" "range") [x, y]

    -- operator chains, with their fixities resolved
    tree t = case applicative t [] of
      Just (f, steps) -> do
        f' <- tree f
        steps' <- forM steps $ \(a, o) -> (\x -> (x, nameTypes cx o)) <$> tree a
        applicativeChain cx pos f' steps'
      Nothing -> operators t

    -- R10: `f <$> a <*> b`, of any length
    applicative t as = case t of
      Node f o a | HsVar _ n <- unLoc o, RLib r <- resolve cx n -> case nrOcc r of
        "<*>" -> applicative f ((a, n) : as)
        "<$>" | not (null as) -> Just (f, (a, n) : as)
        _ -> Nothing
      _ -> Nothing

    operators = \case
      Leaf x -> expr cx env x
      NegTree (Leaf x@(L _ (HsOverLit _ (OverLit _ v)))) -> case v of
        HsIntegral i -> overLiteral cx x (HsIntegral i { il_value = negate (il_value i) })       -- the least Int has no positive
        _ -> negative <$> overLiteral cx x v
      -- Firmiana negates Int and Float only
      NegTree x -> (case listToMaybe (mapMaybe (\l -> typeOf l >>= numType (cxProj cx)) (leaves x)) of
        Just NInteger -> \e -> App (Var (Ref "T5.Integer" (Just "T5.Integer") "negate")) [e]
        Just (NSized _) -> Bin "-" (Num "0")
        _ -> Neg) <$> tree x
      Node a o b
        | Just s <- opName o, s `elem` ["$", "$!"] -> do
            b' <- tree b
            dollar a b'
        | otherwise -> do
            a' <- tree a
            b' <- tree b
            operator o [a', b']

    negative = \case { Num n -> Num ('-' : n); x -> Neg x }
    leaves = \case { Leaf x -> [x]; NegTree x -> leaves x; Node a _ b -> leaves a ++ leaves b }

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
      -- a record of a library that a kernel module has as a record (CreateProcess): its fields are in the table
      _ | Just vs <- forM fs (\(f, v) -> case resolve cx f of { RLib l -> (\row -> (snd (rowFirmiana row), v)) <$> tableRow cx "field" l Nothing; _ -> Nothing }) -> updateOf r vs
      _ -> un "R3" "update of an unknown record"
    updateOf r vs = case r of
      Local _ -> pure (Upd r vs)
      _ -> do
        x <- fresh "r"
        pure (Let [Fun x Nothing [] r] (Upd (Local x) vs))
    conRefOf q@(m, _) = refIn cx m (conName cx q)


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
    | L _ (HsApp _ (L _ (HsVar _ z)) xs) <- f, L _ (ArithSeq _ _ (From a)) <- x, lib z "zip" -> do
        i <- fresh "i"
        v <- fresh "x"
        indexed ("zip" :: String) (Left (Lam [PVar i, PVar v] (Tup [Local v, Local i]))) a xs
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
      HsApp _ (L _ (HsVar _ z)) (L _ (ArithSeq _ _ (From a))) | lib z "zip" -> Just ("zip", Left (builtin "Tuple" "pair"), Just a)
      HsApp _ (L _ (HsApp _ (L _ (HsVar _ z)) g)) (L _ (ArithSeq _ _ (From a))) | lib z "zipWith" -> Just ("zipWith" :: String, Right g, Just a)
      _ -> Nothing
    lib z s = case resolve cx z of { RLib r -> nrOcc r == s; _ -> False }

    indexed _ func start xs = do
      f <- either pure (expr cx env) func
      a <- expr cx env start
      xs' <- expr cx env xs
      let stringy = maybe False (isStringTy (cxProj cx)) (exprType (cxProj cx) (hmHie (cxMod cx)) xs)
          number = exprType (cxProj cx) (hmHie (cxMod cx)) start >>= numType (cxProj cx)
          (to, back) = fromMaybe ([], []) ((,) <$> (number >>= (`conversion` NInt)) <*> (number >>= conversion NInt))
      f' <- case a of
        Num "0" | null back -> pure f
        _ -> do
          i <- fresh "i"
          x <- fresh "x"
          pure (Lam [PVar i, PVar x] (applyLam f [applied back (if a == Num "0" then Local i else Bin "+" (Local i) (if null back then a else number' to a)), Local x]))
      pure (app (App (builtin "List" "indexedMap") [f', if stringy then toChars xs' else xs']) args)


-- | R20: `[n ..]` and `repeat x`. An issue, unless something around it says how many elements are needed.
infinite :: Pos -> String -> String -> Exp -> Exp
infinite pos w k x = App (Hole (Issue Unmapped "R20" w pos)) [Str k, x]

isInfinite' :: Exp -> Bool
isInfinite' = \case
  App (Hole (Issue _ "R20" _ _)) [Str k, _] -> k `elem` ["from", "repeat"]
  Bin o _ x -> o `elem` ["::", "++"] && isInfinite' x
  App (Var (Ref "List" _ "map")) [_, x] -> isInfinite' x
  _ -> False

-- | At least so many elements of it.
cut :: Exp -> Exp -> Exp
cut count = \case
  App (Hole _) [Str "from", Num "0"] -> App (builtin "List" "range") [Num "0", Bin "-" count (Num "1")]
  App (Hole _) [Str "from", Num "1"] -> App (builtin "List" "range") [Num "1", count]
  App (Hole _) [Str "from", a] -> App (builtin "List" "range") [a, Bin "-" (Bin "+" a count) (Num "1")]
  App (Hole _) [Str _, x] -> App (builtin "List" "repeat") [count, x]
  Bin o a x -> Bin o a (cut count x)
  App m [f, x] -> App m [f, cut count x]
  x -> x


-- | R13: an action that only reads the environment, as a value: what does not change while the program runs needs no IO.
withoutIO :: Exp -> Maybe Exp
withoutIO = \case
  App (Var (Ref "T5.IO" _ "map")) [f, a] -> (\x -> applyLam f [x]) <$> withoutIO a
  App (Var (Ref "T5.IO" _ "ok")) [x] -> Just x
  App (Var (Ref "Kernel.IO" _ "lookupEnv")) [n] -> Just (App (Var (Ref "Kernel.Environment" (Just "Kernel.Environment") "lookup")) [n])
  -- R24: a cell of the whole run, and a read of one by a value (T5.Cells)
  App (Var (Ref "Kernel.IORef" _ "newIORef")) [x] -> Just (App (Var (Ref "Kernel.IORef" (Just "Kernel.IORef") "global")) [x])
  App (Var (Ref "Kernel.IORef" _ "readIORef")) [x] -> Just (App (Var (Ref "Kernel.IORef" (Just "Kernel.IORef") "peek")) [x])
  Bind (Var (Ref "T5.IO" _ "chain")) a (PVar v) b -> (\x y -> Let [Fun v Nothing [] x] y) <$> withoutIO a <*> withoutIO b
  Bin "<|" f x -> withoutIO (App f [x])
  Case x as -> Case x <$> mapM (\(p, b) -> (,) p <$> withoutIO b) as
  If c a b -> If c <$> withoutIO a <*> withoutIO b
  _ -> Nothing

-- | A lambda with variables only is applied at once.
applyLam :: Exp -> [Exp] -> Exp
applyLam f as = case f of
  Lam ps b | length ps == length as, all harmless as, Just vs <- mapM (\case { PVar v -> Just v; _ -> Nothing }) ps -> substE (Map.fromList (zip (map locId vs) as)) b
  _ -> app f as


-- | A literal has the type of its place.
number' :: [Exp] -> Exp -> Exp
number' fs = \case { Num n -> Num n; x -> applied fs x }


-- | Functions one after the other: on a value, and as one function.
applied :: [Exp] -> Exp -> Exp
applied fs x = foldl (\a f -> App f [a]) x fs

composed :: [Exp] -> Exp
composed = \case
  [] -> builtin "Basics" "identity"
  fs -> foldr1 (flip (Bin "<<")) fs


-- | A name applied to arguments that are already translated: the place where names get their meaning.
applyName :: Cx -> Env -> LocatedN RdrName -> [Exp] -> Tr Exp
applyName cx env n args = case resolve cx n of
  RProj _ _ | any crashes args -> un "R7" "a crash as an argument: Firmiana would stop before the call"
  RLocal l -> pure (app (Map.findWithDefault (Local l) (locId l) env) args)
  RNone s -> un "-" ("name without a HIE entry: " ++ s)
  RProj q r
    | Just ps <- Map.lookup q (prPatSyns proj) -> buildPatSyn cx q r ps args pos
    | Just ts <- Map.lookup q (prFields proj) -> selector q ts
    -- the fallback, as `(reverse branches, end)`, is computed only if no parser starts: else a list of n items costs n * n
    | q == ("Parse.Primitives", "oneOfWithFallback"), [ps, d] <- args, not (harmless d) -> pure (App (Var (refIn cx "Parse.Primitives" "oneOfElse")) [ps, Lam [PWild] d])
    -- Data.Map.Utils works on the nodes of the tree: it is part of the library module
    | fst q == "Data.Map.Utils", let lib = NameRef (Just (fst q)) (snd q) 0 -> case ty >>= monadic ("Utils." ++ snd q) of
        Just act -> act
        Nothing -> tabled lib
    | Just c <- Map.lookup q (prCons proj) -> convertCall cx pos types args (construct c (conRef cx q r))
    | Map.member q (cxGenerics cx) -> convertCall cx pos types args (genericCall cx pos q r types)
    | Set.member q (prLate proj) -> pure (app (Var r) (Tup [] : args))
    | otherwise -> convertCall cx pos types args (pure . app (Var r))
  RLib r | Just w <- disordered r -> un "R17" w
         | otherwise -> library r
  where
    proj = cxProj cx
    -- R17: what is compared must have Haskell's order
    disordered r = case fst <$> nameTypes cx n of
      Nothing -> Nothing
      Just t
        | any (`isIn` fromMaybe "" (nrMod r)) ["Data.Map", "Data.Set"], w : _ <- mapMaybe (unordered proj) (keysIn proj t) -> Just (w ++ " in the key of a Map or Set")
        | nrOcc r `elem` ["compare", "<", ">", "<=", ">=", "max", "min", "sort", "maximum", "minimum", "comparing"], a : _ <- fst (splitFun t)
        , Just w <- unordered proj (if nrOcc r `elem` ["sort", "maximum", "minimum"] then fromMaybe a (elemTy proj a) else a) -> Just ("comparison of " ++ w)
        | nrOcc r == "sortOn", TyFun _ k : _ <- fst (splitFun t), Just w <- unordered proj k -> Just ("comparison of " ++ w)
        | otherwise -> Nothing
    pos = nameAt n
    un r w = hole Unmapped r w pos
    types = nameTypes cx n
    ty = fst <$> types

    selector (_, f) ts = case [ t | q <- nub ts, Just t <- [Map.lookup q (prTypes proj)] ] of
      [t] | tiAlias t -> pure $ case args of
              [] -> Acc (fieldName f)
              a : as -> app (Get a (fieldName f)) as
          | [c] <- tiCons t -> do
              x <- fresh "r"
              let con = refIn cx (fst (ciType c)) (conName cx (fst (ciType c), ciName c))
                  body s = Case s [(PCon con [PVar x], Get (Local x) (fieldName f))]
              case args of
                [] -> (\v -> Lam [PVar v] (body (Local v))) <$> fresh "v"
                a : as -> pure (app (body a) as)
          -- as in Haskell: the constructors that have the field, and a fault for the others
          | has <- [ c | c <- tiCons t, maybe False (f `elem`) (ciFields c) ], not (null has), all recorded has -> do
              x <- fresh "r"
              let con c = refIn cx (fst (ciType c)) (conName cx (fst (ciType c), ciName c))
                  other = [ (PWild, App (Var (Ref "T5.Crash" (Just "T5.Crash") "error")) [Str ("No match in record selector " ++ f)]) | length has < length (tiCons t) ]
                  body s = Case s ([ (PCon (con c) [PVar x], Get (Local x) (fieldName f)) | c <- has ] ++ other)
              case args of
                [] -> (\v -> Lam [PVar v] (body (Local v))) <$> fresh "v"
                a : as -> pure (app (body a) as)
      _ -> un "R3" "selector of a record with several constructors"
      where recorded c = case conKind cx c of { WithRecord _ -> True; _ -> False }

    crashes = \case { App (Var (Ref "T5.Crash" _ "crash")) as -> length as >= 3; _ -> False }

    construct c r as = case conKind cx c of
      Plain -> pure (app (Var r) as)
      Alias fs | length as == length fs -> pure (Rec (zip fs as))
               | otherwise -> pure (app (Var r) as)
      WithRecord fs -> do
        extra <- forM (drop (length as) fs) fresh
        let b = App (Var r) [Rec (zip fs (as ++ map Local extra))]
        pure (if null extra then b else Lam (map PVar extra) b)

    binary o = case args of
      [a, b] -> Bin o a b
      a : b : as -> app (Bin o a b) as
      _ -> app (Op o) args

    library r = case (nrOcc r, args) of
      (":", _) | stringResult -> pure (app (builtin "String" "cons") args)
               | otherwise -> pure (binary "::")
      ("[]", []) | stringResult -> pure (Str "")
                 | otherwise -> pure (Lst [])
      ("()", []) -> pure (Tup [])
      ("Unit", []) -> pure (Tup [])
      ("(,)", [a, b]) -> pure (Tup [a, b])
      ("(,)", _) -> pure (app (builtin "Tuple" "pair") args)
      (s, _) | take 2 s == "(,", all (`elem` "(,)") s -> needs (length s - 1) (pure . tupE)
      -- two slices of different buffers can hold the same bytes
      (s, _) | isInstance r, s `elem` ["==", "/="], Just (a : _, _) <- splitFun <$> ty, shortTy proj a == "ByteString" ->
                 needs 2 (\as -> let same = App (Var (Ref "Kernel.ByteString" (Just "Kernel.ByteString") "equal")) as in pure (if s == "==" then same else App (builtin "Basics" "not") [same]))
             | isInstance r, s `elem` ["==", "/=", "<", ">", "<=", ">=", "&&", "||"] -> pure (binary s)
             | isInstance r, s `elem` ["+", "-", "*"] -> case splitFun <$> ty of
                 Just (a : _, _) | isJust (numType proj a) -> pure (binary s)
                                 | TyVar _ <- a -> pure (binary s)
                                 | otherwise -> noNumber ("arithmetic at " ++ shortTy proj a) a
                 _ -> un "R14" "arithmetic at an unknown type"
      ("++", _) -> pure (binary "++")
      (".", _) -> case args of
        [f, g] -> pure (Bin "<<" f g)
        _ -> pure (app (Op "<<") args)
      ("$", _) -> pure (binary "<|")
      ("$!", _) -> pure (binary "<|")
      ("seq", _ : b : as) -> pure (app b as)
      ("unsafePerformIO", act : as) | Just x <- withoutIO act -> pure (app x as)
      ("maybe", d : f : m : as) -> (`app` as) <$> elimMaybe d f m
      ("fromMaybe", d : m : as) -> (`app` as) <$> defaultMaybe d m
      ("either", f : g : x : as) -> do
        a <- fresh "err"
        b <- fresh "value"
        pure (app (Case x [ (PCon (builtinRef "Result" "Err") [PVar a], app f [Local a]), (PCon (builtinRef "Result" "Ok") [PVar b], app g [Local b]) ]) as)
      ("findWithDefault", d : k : m : as) | not (eagerOk d) -> do
        v <- fresh "value"
        pure (app (Case (App (inMap "lookup") [k, m]) [(PCon (builtinRef "Maybe" "Just") [PVar v], Local v), (PCon (builtinRef "Maybe" "Nothing") [], d)]) as)
      ("flip", f : x : y : as) -> pure (app f (y : x : as))
      ("<|>", [a, b]) | Just (MLib "Maybe") <- monadOf proj . snd . splitFun <$> ty ->
        if harmless b then pure (App (Var (Ref "T5.Maybe" (Just "T5.Maybe") "orElse")) [a, b]) else do
          v <- fresh "found"
          pure (Case a [(PCon (builtinRef "Maybe" "Nothing") [], b), (PVar v, Local v)])
      (s, _) | nrMod r == Just "GHC.Internal.Text.Read", s `elem` ["read", "readMaybe", "reads"], Just res <- snd . splitFun <$> ty ->
        let value = case expand proj res of
              TyCon _ [a] | s == "readMaybe" -> a
              TyCon _ [a] | s == "reads" -> case expand proj a of { TyCon _ (b : _) -> b; b -> b }
              a -> a
        in case numType proj value of
          Just NInt -> pure (app (Var (Ref "T5.Read" (Just "T5.Read") s)) args)
          Just NFloat -> pure (app (Var (Ref "T5.Read" (Just "T5.Read") (s ++ "Float"))) args)
          Just n' | s /= "reads", Just fs <- conversion NInt n' -> needs 1 $ \as ->
            let number = App (Var (Ref "T5.Read" (Just "T5.Read") s)) as in pure (if s == "read" then applied fs number else App (builtin "Maybe" "map") [composed fs, number])
          _ -> un "R16" (s ++ " at " ++ shortTy proj value)
      ("genericIndex", _) | Just (_ : i : _, _) <- splitFun <$> ty, Just fs <- numType proj i >>= (`conversion` NInt) ->
        needs 2 (\case { [xs, n'] -> pure (App (Var (Ref "T5.List" (Just "T5.List") "index")) [xs, number' fs n']); _ -> un "R12" "genericIndex" })
      ("Tip", []) -> pure (if maybe False ((== "Data.Set") . take 8) (nrMod r) then Var (Ref "T5.Set" (Just "T5.Set") "empty") else inMap "empty")
      -- too few arguments for the rules above: name the missing ones
      (s, _) | Just n' <- lookup s [("maybe", 3), ("fromMaybe", 2), ("either", 3), ("seq", 2), ("flip", 3)], length args < n' -> etaTo n'
      (s, _) | isInstance r, Just act <- numeric s =<< ty -> act
      ("coerce", _) | Just (TyFun a b) <- expand proj <$> ty, Just f <- coercion a b -> needs 1 (\case { [x] -> f x; _ -> un "R3" "coerce" })
      ("iterate", [f, x]) -> pure (App (Hole (Issue Unmapped "R20" "iterate" pos)) [f, x])
      ("iterate", _) -> un "R20" "iterate"
      ("!!", [App (Hole (Issue _ "R20" "iterate" _)) [f, x], k]) -> pure (App (Var (Ref "T5.List" (Just "T5.List") "iterated")) [f, x, k])
      -- an infinite list gets its length from the lists that it goes with
      ("repeat", [x]) -> pure (infinite pos "repeat" "repeat" x)
      ("repeat", _) -> un "R20" "repeat"
      ("take", [k, x]) | isInfinite' x -> do
        l <- fresh "count"
        pure $ (if stringResult then fromChars else id) (if atomic k then App (builtin "List" "take") [k, cut k x] else Let [Fun l Nothing [] k] (App (builtin "List" "take") [Local l, cut (Local l) x]))
      (s, _) | Just n' <- lookup s zips, any isInfinite' args ->
        if length args < n' then etaTo n' else zipped n' s
      ("cycle", _) -> un "R20" "cycle"
      (s, _) | isInstance r || any (`isIn` fromMaybe "" (nrMod r)) ["Control.Monad", "Data.Map", "Data.IntMap", "Data.Set", "Data.Vector"], Just t <- ty -> case monadic (if isInstance r || any (`isIn` fromMaybe "" (nrMod r)) ["Control", "Data.Vector"] then s else "Map." ++ s) t of
        Nothing -> tabled r
        Just act
          -- R15: the collected characters are a String
          | s `elem` ["mapM", "traverse", "forM", "for", "sequence", "sequenceA", "zipWithM", "replicateM", "filterM"]
          , (as, res) <- splitFun t, maybe False (isStringTy proj) (elemTy proj res) ->
              if length args < length as then etaTo (length as) else do
                e <- act
                m <- method cx pos res "map" []
                pure (apLast m [builtin "String" "fromList", e])
          | otherwise -> act
      _ -> tabled r
    isIn x y = take (length x) y == x

    inMap k = Var (Ref "T5.Map" (Just "T5.Map") k)
    noNumber w t = case tyHead (expand proj t) of
      Just c | Just "R23" <- ruleOf c -> un "R23" w
      _ -> un "R14" w

    zips = [("zip", 2), ("zip3", 3), ("zip4", 4), ("zipWith", 3), ("zipWith3", 4), ("zipWithM", 3), ("zipWithM_", 3)]
    zipped n' s = case [ (i, x) | (i, x) <- zip [0 ..] (take n' args), i >= first, not (isInfinite' x) ] of
      [] -> un "R20" (s ++ " of infinite lists only")
      (i, x) : _ -> do
        l <- fresh "list"
        let stringy = maybe False (\t -> case drop i (fst (splitFun t)) of { u : _ -> isStringTy proj u; _ -> False }) ty
            list = if atomic x then x else Local l
            count = if stringy then App (Var (Ref "T5.String" (Just "T5.String") "length")) [list] else App (builtin "List" "length") [list]
        e <- applyName cx env n [ if j == i then list else if isInfinite' y then cut count y else y | (j, y) <- zip [0 ..] args ]
        pure (if atomic x then e else Let [Fun l Nothing [] x] e)
      where first = if take 7 s == "zipWith" then 1 else 0 :: Int

    -- `coerce` through newtypes: the constructor, its argument, or that for each element
    coercion :: Ty -> Ty -> Maybe (Exp -> Tr Exp)
    coercion a0 b0
      | same a b = Just pure
      | TyCon c xs@(_ : _) <- a, TyCon d ys@(_ : _) <- b, nrOcc c == nrOcc d, nrMod c == nrMod d, and (zipWith same (init xs) (init ys)), Just f <- coercion (last xs) (last ys) = Just $ \x -> do
          v <- fresh "x"
          m <- method cx pos a "map" [last xs, last ys]
          e <- f (Local v)
          pure (App m [case e of { App g [Local v'] | v' == v -> g; _ -> Lam [PVar v] e }, x])
      | Just (c, con, u) <- wrapper b, Just f <- coercion a u = Just (\x -> f x >>= \e -> construct c con [e])
      | Just (c, con, u) <- wrapper a, Just f <- coercion u b = Just $ \x -> do
          v <- fresh "x"
          f =<< case conKind cx c of
            Plain -> pure (Case x [(PCon con [PVar v], Local v)])
            Alias [k] -> pure (Get x k)
            WithRecord [k] -> pure (Case x [(PCon con [PVar v], Get (Local v) k)])
            _ -> un "R3" "coerce"
      | otherwise = Nothing
      where
        a = expand proj a0
        b = expand proj b0
        same x y = tyKey (deepExpand proj x) == tyKey (deepExpand proj y)
        wrapper u = case u of
          TyCon h as | Just q <- qname h, Just ti <- Map.lookup q (prTypes proj), tiNewtype ti, [c] <- tiCons ti, Just (vs, [field]) <- Map.lookup q (prFieldTys proj) ->
            Just (c, refIn cx (fst q) (conName cx (fst q, ciName c)), if null vs then field else subst (Map.fromList (zip vs as)) field)
          _ -> Nothing

    -- R14, R16: by the types
    numeric :: String -> Ty -> Maybe (Tr Exp)
    numeric s t
      | s `elem` ["fromIntegral", "toInteger", "fromInteger"], a : _ <- as = Just $ case (,) <$> numType proj a <*> numType proj res of
          Just (x, y) | Just fs <- conversion x y -> pure $ case args of
            [] -> composed fs
            -- a literal has the type of its place
            v : more -> app (applied fs v) more
          _ -> noNumber (s ++ ": " ++ shortTy proj a ++ " to " ++ shortTy proj res) (if isJust (numType proj a) then res else a)
      | s == "show", [a] <- as, shortTy proj a == "HttpExceptionContent" = Just (pure (app (Var (Ref "Kernel.Http" (Just "Kernel.Http") "showException")) args))
      | s `elem` ["show"], [a] <- as = Just $ case maybe (showAt proj (showProject proj (refIn cx)) False a) Just (showException proj a) of
          Just f -> pure (app f args)
          Nothing -> un "R16" ("show at " ++ shortTy proj a)
      | s `elem` binaries, a : _ <- as = Just (needs 2 (at a))
      | s `elem` ["complement", "even", "odd", "popCount"], a : _ <- as = Just (needs 1 (at a))
      | s `elem` ["negate", "abs"], a : _ <- as, numType proj a == Just NInteger = Just (needs 1 (at a))
      | s == "negate", a : _ <- as, Just (NSized _) <- numType proj a = Just (needs 1 (\case { [x] -> pure (Bin "-" (Num "0") x); _ -> un "R14" s }))
      | s `elem` ["minBound", "maxBound"] = Just (if isCharTy proj res then pure (Chr (if s == "minBound" then '\0' else '\x10FFFF')) else at res [])
      | s == "fromEnum", a : _ <- as, isCharTy proj a = Just (pure (app (builtin "Char" "toCode") args))
      | s == "toEnum", isCharTy proj res = Just (pure (app (builtin "Char" "fromCode") args))
      | s `elem` ["fromEnum", "toEnum"] = Just (un "R14" (s ++ " at " ++ shortTy proj (if s == "toEnum" then res else firstOr res as)))
      | otherwise = Nothing
      where
        (as, res) = splitFun t
        firstOr d xs = case xs of { x : _ -> x; [] -> d }
        binaries = ["div", "mod", "quot", "rem", "divMod", "quotRem", "^", ".&.", ".|.", "xor", "shiftL", "shiftR", "unsafeShiftL", "unsafeShiftR", "testBit"]
        at a xs = case numType proj a >>= \n' -> arithmetic n' s xs of
          Just e -> pure e
          Nothing -> noNumber (s ++ " at " ++ shortTy proj a) a

    isInstance r = maybe False (\m -> take 3 m == "GHC") (nrMod r)
    stringResult = maybe False (isStringTy proj . snd . splitFun) ty

    -- the missing arguments get names
    etaTo n' = do
      missing <- mapM (const (fresh "v")) [length args + 1 .. n']
      -- what is computed is computed once, as by a partial application
      given <- forM args $ \a -> if harmless a || isInfinite' a then pure (a, []) else (\x -> (Local x, [Fun x Nothing [] a])) <$> fresh "given"
      e <- Lam (map PVar missing) <$> applyName cx env n (map fst given ++ map Local missing)
      pure (case concatMap snd given of { [] -> e; ds -> Let ds e })
    needs :: Int -> ([Exp] -> Tr Exp) -> Tr Exp
    needs k f
      | length args < k = etaTo k
      | otherwise = (`app` drop k args) <$> f (take k args)


    -- R10, R11, R22. `t` is the type of this occurrence; Nothing: not one of these names.
    monadic :: String -> Ty -> Maybe (Tr Exp)
    monadic s t = case s of
      _ | s `elem` ["fmap", "<$>", "liftM", "liftA"] -> Just $ case as of
            f : x : _ -> case containerKind x of
              Just m -> case args of
                [] -> pure m
                [g] -> pure (App m [g])
                g : y : rest -> pure (app (apLast m [g, y]) rest)
              Nothing -> case expand proj x of
                TyFun _ _ -> needs 2 (\case { [g, h] -> pure (Bin "<<" g h); _ -> un "R10" "fmap" })
                _ | [a, b] <- mapMaybe id [fst' f, elemTy proj res] -> (\m -> partialLast m args) <$> meth x "map" [a, b]
                  | otherwise -> (\m -> partialLast m args) <$> meth x "map" []
            _ -> un "R10" (s ++ " of unknown type")
        | s `elem` ["pure", "return"] -> Just (case args of
            [x] | MLib "List" <- monadOf proj res -> pure (Lst [x])
            _ -> (\m -> partialLast m args) <$> meth res "ok" (take 1 as))
        -- monadic like `liftM2`, also where `<*>` collects errors; an instance may say `(<*>) = ap`
        | s == "ap" -> Just $ needs 2 $ \case
            [f, x] | mf : mx : _ <- as -> do
              g <- fresh "func"
              m <- meth mx "map" (elems [mx, res])
              bindTo mf res f (PVar g) (App m [Local g, x])
            _ -> un "R10" s
        | s == "<*>" -> Just $ needs 2 $ \case
            [f, x] | mf : mx : _ <- as -> strictly mf [x] $ do
              m <- meth mx "andMap" (elems [mx, res])
              pure (Bin "|>" f (App m [x]))
            _ -> un "R10" "<*>"
        | s `elem` ["$>", "<&>", "<$"] -> Just $ needs 2 $ \xs -> case (s, xs, as) of
            ("<&>", [x, f], tx : _) -> mapped tx f x
            ("$>", [x, v], tx : _) -> mapped tx (Lam [PWild] v) x
            (_, [v, x], _ : tx : _) -> mapped tx (Lam [PWild] v) x
            _ -> un "R10" s
        | s == "<*" -> Just $ needs 2 $ \case
            [x, y] | tx : ty' : _ <- as -> strictly ty' [y] $ do
              o <- meth tx "map" (maybe [] (\a -> [a, TyFun TyOther a]) (elemTy proj tx))
              m <- meth ty' "andMap" []
              pure (Bin "|>" (App o [builtin "Basics" "always", x]) (App m [y]))
            _ -> un "R10" s
        | s `elem` ["liftA2"] -> Just $ needs 3 $ \case
            [f, x, y] | tf : tx : ty' : _ <- as, ([a, b], c) <- splitAt2 tf ->
              applicativeSteps cx pos f [(x, tx, a, TyFun b c), (y, ty', b, c)]
            _ -> un "R10" s
        | s == "liftA3" -> Just $ needs 4 $ \case
            [f, x, y, z] | tf : tx : ty' : tz : _ <- as, (a : b : c : more, d) <- splitFun tf, r <- foldr TyFun d more ->
              applicativeSteps cx pos f [(x, tx, a, TyFun b (TyFun c r)), (y, ty', b, TyFun c r), (z, tz, c, r)]
            _ -> un "R10" s
        | Just k <- lookup s [("liftM2", 2), ("liftM3", 3), ("liftM4", 4), ("liftM5", 5)] -> Just $ needs (k + 1) $ \case
            f : xs | tf : txs <- as -> liftMonadic f (zip xs txs) (snd (splitFun tf))
            _ -> un "R10" s
        | s == "*>" -> Just $ needs 2 $ \case
            -- the caller says whether it stops or collects
            [x, y] | tx : _ <- as, MVar _ <- monadOf proj tx -> (\m -> App m [x, y]) <$> meth res "andDo" (elems [tx, res])
            [x, y] | tx : _ <- as -> if stops tx then bindTo tx res x PWild y else do
              f <- (\v -> Lam [PWild, PVar v] (Local v)) <$> fresh "v"
              case elems [tx, res] of
                [a, b] -> applicativeSteps cx pos f [(x, tx, a, TyFun b b), (y, res, b, b)]
                _ -> un "R10" s
            _ -> un "R10" s
        | s == ">>" -> Just $ needs 2 $ \case
            [x, y] | tx : _ <- as -> bindTo tx res x PWild y
            _ -> un "R9" s
        | s `elem` [">>=", "=<<"] -> Just $ case args of
            _ | length args < 2, s == ">>=", tx : _ <- as -> (`app` args) <$> meth tx "chain" (elems [tx, res])
            _ -> needs 2 $ \case
              [x, y] | ta : tb : _ <- as ->
                let (m, f, tm) = if s == ">>=" then (x, y, ta) else (y, x, tb) in bindF tm res m f
              _ -> un "R9" s
        | s `elem` [">=>", "<=<"] -> Just $ needs 3 $ \case
            [f, g, x] | ta : tb : _ <- as ->
              let (h, k, th) = if s == ">=>" then (f, g, ta) else (g, f, tb) in bindF (snd (splitFun th)) res (app h [x]) k
            _ -> un "R9" s
        | s == "join" -> Just $ needs 1 $ \case
            [x] | tx : _ <- as -> bindF tx res x (builtin "Basics" "identity")
            _ -> un "R9" s
        | s == "void" -> Just $ needs 1 $ \case
            [x] | tx : _ <- as -> mapped tx (Lam [PWild] (Tup [])) x
            _ -> un "R10" s
        | s `elem` ["when", "unless"] -> Just $ needs 2 $ \case
            [c, m] -> do
              o <- meth res "ok" [unit]
              let nothing = App o [Tup []]
              pure (if s == "when" then If c m nothing else If c nothing m)
            _ -> un "R11" s
        | s == "guard", MLib "Maybe" <- monadOf proj res -> Just $ needs 1 $ \case
            [c] -> pure (If c (App (builtin "Maybe" "Just") [Tup []]) (builtin "Maybe" "Nothing"))
            _ -> un "R11" s
        | s `elem` ["mapM", "traverse"], _ : tx : _ <- as -> Just (traversal (containerOf proj tx) tx args)
        | s `elem` ["forM", "for"], tx : _ <- as -> Just $ needs 2 $ \case
            [x, f] -> traversal (containerOf proj tx) tx [f, x]
            _ -> un "R11" s
        | s `elem` ["mapM_", "traverse_"], tf : tx : _ <- as -> Just (each (effect s) (containerOf proj tx) tf tx args)
        | s `elem` ["forM_", "for_"], tx : tf : _ <- as -> Just $ needs 2 $ \case
            [x, f] -> each (effect s) (containerOf proj tx) tf tx [f, x]
            _ -> un "R11" s
        | s == "imapM_", tf : tx : _ <- as, Just a <- elemTy proj tx, ([i, _], m) <- splitAt2 tf -> Just $ needs 2 $ \case
            [f, x] -> do
              (p, k, v) <- pairPat
              g <- meth res "forEach" [pairTy i a, fromMaybe unit (elemTy proj m)]
              pure (App g [Lam [p] (applyLam f [k, v]), App (builtin "Vector" "toIndexedList") [x]])
            _ -> un "R11" s
        | s `elem` ["sequence", "sequenceA"], tx : _ <- as -> Just $ case containerOf proj tx of
            CList -> (`app` args) <$> meth res "sequence" (maybe [] pure (elemTy proj =<< elemTy proj tx))
            c -> needs 1 (\xs -> traversal c tx (builtin "Basics" "identity" : xs))
        | s `elem` ["sequence_", "sequenceA_"], tx : _ <- as, Just m <- elemTy proj tx ->
            Just (each (effect s) (containerOf proj tx) (TyFun m m) tx (builtin "Basics" "identity" : args))
        | s == "foldM", tf : _ : tx : _ <- as -> Just $ case containerOf proj tx of
            CList | (b : a : _, _) <- splitFun tf -> (`app` args) <$> meth res "foldM" [a, b]
            c | Just list <- listOf' c, (b : a : _, _) <- splitFun tf -> needs 3 $ \case
                  [f, z, x] -> (\m -> app m [f, z, list x]) <$> meth res "foldM" [a, b]
                  _ -> un "R11" s
              | otherwise -> container c
        -- from the right: over the reversed list
        | s `elem` ["foldrM", "Utils.foldrM"], tf : _ : tx : _ <- as, Just list <- listOf' (containerOf proj tx), (a : b : _, _) <- splitFun tf -> Just $ needs 3 $ \case
            [f, z, x] -> do
              acc <- fresh "state"
              v <- fresh "x"
              m <- meth res "foldM" [a, b]
              pure (App m [Lam [PVar acc, PVar v] (applyLam f [Local v, Local acc]), z, App (builtin "List" "reverse") [list x]])
            _ -> un "R11" s
        | s `elem` ["zipWithM", "zipWithM_"] -> Just $ needs 3 $ \xs -> case as of
            [tf, tx, ty'] | all (\u -> containerOf proj u `elem` [CList, CString]) [tx, ty'], m <- snd (splitFun tf), [f, x, y] <- xs ->
              let chars u = if containerOf proj u == CString then toChars else id
                  pairs = App (builtin "List" "map2") [f, chars tx x, chars ty' y]
              in if s == "zipWithM" then (`app` [pairs]) <$> meth res "sequence" (maybe [] pure (elemTy proj m))
                 else (`app` [builtin "Basics" "identity", pairs]) <$> meth res "forEach" (maybe [] (\a -> [m, a]) (elemTy proj m))
            _ -> un "R11" (s ++ " at another type than List")
        | s `elem` ["replicateM", "replicateM_"] -> Just $ needs 2 $ \case
            [k, x] | _ : m : _ <- as, containerOf proj m /= CString ->
              let copies = App (builtin "List" "repeat") [k, x]
              in if s == "replicateM" then (`app` [copies]) <$> meth res "sequence" (maybe [] pure (elemTy proj m))
                 else (`app` [builtin "Basics" "identity", copies]) <$> meth res "forEach" (maybe [] (\a -> [m, a]) (elemTy proj m))
            _ -> un "R11" s
        | s == "filterM" -> Just $ needs 2 $ \case
            [f, x] | _ : tx : _ <- as, containerOf proj tx == CList -> do
              v <- fresh "x"
              keep <- fresh "keep"
              m <- meth res "map" []
              tr <- meth res "traverse" []
              let one = App m [Lam [PVar keep] (If (Local keep) (App (builtin "Maybe" "Just") [Local v]) (builtin "Maybe" "Nothing")), app f [Local v]]
              pure (App m [App (builtin "List" "filterMap") [builtin "Basics" "identity"], App tr [Lam [PVar v] one, x]])
            _ -> un "R11" s
        -- monoids
        | s `elem` ["<>", "mappend"] -> Just (append (firstOf as res))
        | s == "mempty" -> Just (if isStringTy proj res then pure (Str "") else if isListTy proj res then pure (Lst []) else (`app` args) <$> monoidFn cx pos res "empty")
        | s == "mconcat" -> Just ((`app` args) <$> monoidFn cx pos res "concat")
        | s `elem` ["foldMap", "Utils.mmap"], _ : tx : _ <- as, Just list <- listOf' (containerOf proj tx) -> Just $ needs 2 $ \case
            [f, x] -> (\c -> App c [App (builtin "List" "map") [f, list x]]) <$> monoidFn cx pos res "concat"
            _ -> un "R12" s
        | s `elem` ["Map.foldMapWithKey", "Utils.mmapWithKey"] -> Just $ needs 2 $ \case
            [f, x] -> (\c -> App c [App (inMap "toListWith") [f, x]]) <$> monoidFn cx pos res "concat"
            _ -> un "R12" s
        | s == "Utils.mintersectWithKey" -> Just $ needs 3 $ \case
            [f, x, y] -> (\c -> App c [App (inMap "elems") [App (inMap "intersectionWithKey") [f, x, y]]]) <$> monoidFn cx pos res "concat"
            _ -> un "R12" s
        -- R12: the functions of Data.Map and Data.Map.Utils with an effect, over the list of keys and values
        | s `elem` ["Map.traverseWithKey", "Map.traverseMaybeWithKey"], _ : tx : _ <- as -> Just $ needs 2 $ \case
            [f, x] -> overMap (s == "Map.traverseMaybeWithKey") tx (\k v -> applyLam f [k, v]) x
            _ -> un "R12" s
        | s == "Utils.intersectSetWithKeyA", _ : tx : _ <- as -> Just $ needs 3 $ \case
            [f, x, ks] -> overMap False tx (\k v -> applyLam f [k, v]) (App (inMap "restrictKeys") [x, ks])
            _ -> un "R12" s
        | s `elem` ["Utils.fromKeysA", "Utils.fromSetA"], _ : tx : _ <- as, Just tk <- elemTy proj tx -> Just $ needs 2 $ \case
            [f, x] -> keyed False tk tk (\p -> (PVar p, Local p, applyLam f [Local p])) (if s == "Utils.fromSetA" then App (inSet "toList") [x] else x)
            _ -> un "R12" s
        | s == "Utils.traverse_", tf : tx : _ <- as -> Just (each "forEachA" CMap tf tx args)
        | s == "Utils.traverseWithKey_", tf : tx : _ <- as, Just tv <- elemTy proj tx -> Just $ needs 2 $ \case
            [f, x] -> do
              (p, k, v) <- pairPat
              m <- meth res "forEachA" [pairTy (keyTy proj tx) tv, unit]
              let _ = tf in pure (App m [Lam [p] (applyLam f [k, v]), App (inMap "toList") [x]])
            _ -> un "R12" s
        | s `elem` ["Utils.foldrWithKeyM", "Utils.foldlWithKeyM"], _ : tz : tx : _ <- as, Just tv <- elemTy proj tx -> Just $ needs 3 $ \case
            [f, z, x] -> do
              (p, k, v) <- pairPat
              acc <- fresh "state"
              m <- meth res "foldM" [pairTy (keyTy proj tx) tv, tz]
              pure (App m [Lam [PVar acc, p] (applyLam f [k, v, Local acc]), z, App (inMap (if s == "Utils.foldrWithKeyM" then "toDescList" else "toList")) [x]])
            _ -> un "R12" s
        | s `elem` ["Utils.mtraverseWithKey", "Utils.mindexedTraverse", "Utils.mindexedTraverseWithKey"], Just tm <- elemTy proj res -> Just $ needs 2 $ \case
            [f, x] -> do
              (p, k, v) <- pairPat
              i <- fresh "i"
              steps <- pure $ case s of
                "Utils.mtraverseWithKey" -> App (inMap "toListWith") [f, x]
                "Utils.mindexedTraverse" -> App (builtin "List" "indexedMap") [f, App (inMap "elems") [x]]
                _ -> App (builtin "List" "indexedMap") [Lam [PVar i, p] (applyLam f [Local i, k, v]), App (inMap "toList") [x]]
              m <- meth res "map" [listTy tm, tm]
              q <- meth res "sequence" [tm]
              c <- monoidFn cx pos tm "concat"
              pure (App m [c, App q [steps]])
            _ -> un "R12" s
        -- the ways to merge: plain functions, or functions with an effect
        | s `elem` ["Map." ++ m | m <- ["mapMissing", "mapMaybeMissing", "dropMissing", "preserveMissing", "zipWithMatched", "zipWithMaybeMatched"]], Just (f, b) <- tactic, not f ->
            Just $ needs (length as) $ \xs -> do
              o <- methodOver b "ok"
              pure (App (inMap (if take 7 (drop 4 s) == "zipWith" then "okMatched" else "okMissing")) [o, app (inMap (drop 4 s)) xs])
        | s `elem` ["Map.traverseMissing", "Map.zipWithAMatched"], Just (_, b) <- tactic -> Just $ needs 1 $ \xs -> do
            m <- methodOver b "map"
            pure (App (inMap (drop 4 s)) (m : xs))
        | s `elem` ["Map.traverseMaybeMissing", "Map.zipWithMaybeAMatched"] -> Just $ needs 1 $ \case
            [f] -> pure f
            _ -> un "R12" s
        | s == "Map.mergeA", _ : _ : _ : tx : _ <- as, Just tr <- inner res -> Just $ needs 5 $ \case
            [f, g, h, x, y] -> do
              (p, k, v) <- pairPat
              let tk = keyTy proj tx
                  step = TyVar (NameRef Nothing "step" 0)
              m <- meth res "map" [maybeTy tr, pairTy tk (maybeTy tr)]
              tv <- meth res "traverse" [pairTy tk step, pairTy tk (maybeTy tr)]
              o <- meth res "map" [listTy (pairTy tk (maybeTy tr)), TyOther]
              pure (App o [inMap "fromMaybes", App tv [Lam [p] (App m [App (builtin "Tuple" "pair") [k], v]), App (inMap "mergeSteps") [f, g, h, x, y]]])
            _ -> un "R12" s
        -- R22
        | s `elem` ["get", "put", "gets", "modify", "modify'", "state"], Just l <- stateLib res ->
            Just (pure (app (stateFn l (if s == "modify'" then "modify" else s)) args))
        | Just f <- lookup s [("runState", "run"), ("evalState", "eval"), ("execState", "exec"), ("runStateT", "run"), ("evalStateT", "eval"), ("execStateT", "exec")]
        , m : _ <- as -> Just $ case stateLib m of
            Just l -> pure (app (stateFn l f) args)
            Nothing -> noMonad "R22" m s
        | s == "StateT", Just l <- stateLib res -> Just (pure (app (stateFn l l) args))
        | s == "lift", Just l <- stateLib res, l /= "State" -> Just (pure (app (stateFn l "lift") args))
        | s `elem` ["get", "put", "gets", "modify", "modify'", "state", "StateT", "lift"] -> Just (noMonad "R22" res s)
      _ -> Nothing
      where
        (as, res) = splitFun t
        unit = TyCon (NameRef (Just "GHC.Tuple") "Unit" 0) []
        fst' f = case splitFun f of { (a : _, _) -> Just a; _ -> Nothing }
        firstOf xs d = case xs of { x : _ -> x; [] -> d }
        meth m k es = method cx pos m k es
        inSet k = Var (Ref "T5.Set" (Just "T5.Set") k)
        listTy a = TyCon (NameRef (Just "GHC.Types") "List" 0) [a]
        pairTy a b = TyCon (NameRef (Just "GHC.Tuple") "Tuple2" 0) [a, b]
        mapTy k v = TyCon (NameRef (Just "Data.Map.Internal") "Map" 0) [k, v]
        pairPat = (\k v -> (PTup [PVar k, PVar v], Local k, Local v)) <$> fresh "key" <*> fresh "value"

        -- the elements of a container as a list
        listOf' c = case c of
          CList -> Just id
          CString -> Just toChars
          CMap -> Just (\x -> App (inMap "elems") [x])
          CSet -> Just (\x -> App (inSet "toList") [x])
          CMaybe -> Just (\x -> App (Var (Ref "T5.Maybe" (Just "T5.Maybe") "toList")) [x])
          CVector -> Just (\x -> App (builtin "Vector" "toList") [x])
          CProj q | Just name <- memberName proj q "foldr" -> Just (\x -> App (Var (refIn cx (fst q) name)) [Op "::", Lst [], x])
          _ -> Nothing

        -- `M.map T5.Map.fromList (M.traverse (\( k, v ) -> M.map (Tuple.pair k) (f k v)) (T5.Map.toList dict))`
        overMap maybes tx f x = case elemTy proj tx of
          Just e -> do
            (p, k, v) <- pairPat
            let tk = keyTy proj tx
            keyed maybes tk (pairTy tk e) (\_ -> (p, k, f k v)) (App (inMap "toList") [x])
          Nothing -> un "R12" s
        keyed maybes tk te step xs = case inner res of
          Just b -> do
            l <- fresh "key"
            let (p, k, e) = step l
                b' = if maybes then maybeTy b else b
            m <- meth res "map" [b', pairTy tk b']
            tv <- meth res "traverse" [te, pairTy tk b']
            o <- meth res "map" [listTy (pairTy tk b'), mapTy tk b]
            pure (App o [inMap (if maybes then "fromMaybes" else "fromList"), App tv [Lam [p] (App m [App (builtin "Tuple" "pair") [k], e]), xs]])
          Nothing -> un "R12" s

        -- the functor of a merge tactic: is it Identity, and the type of its actions
        tactic = case expand proj res of
          TyCon c (f : more) | take 4 (nrOcc c) == "When" -> Just (fmap nrOcc (tyHead f) == Just "Identity", case f of
            TyCon g gs -> TyCon g (gs ++ take 1 (reverse more))
            _ -> TyApp f (take 1 (reverse more)))
          _ -> Nothing
        methodOver b k = case elemTy proj b of
          Just e -> meth b k (if k == "ok" then [maybeTy e] else [e, maybeTy e])
          Nothing -> meth b k []
        elems ts = maybe [] id (mapM (elemTy proj) ts)
        splitAt2 f = let (xs, r) = splitFun f in case xs of { a : b : more -> ([a, b], foldr TyFun r more); _ -> (xs, r) }

        mapped tm f m = do
          g <- meth tm "map" (case elemTy proj tm of { Just a | Just b <- elemTy proj res -> [a, b]; _ -> [] })
          pure (apLast g [f, m])

        -- list and pair functors have Firmiana functions with another treatment of String
        containerKind x
          | isStringTy proj x || (isListTy proj x && isStringTy proj res) = Nothing
          | otherwise = case expand proj x of
              TyCon c [_, _] | nrOcc c `elem` ["Tuple2", "(,)"] -> Just (builtin "Tuple" "mapSecond")
              _ | containerOf proj x == CMap -> Just (inMap "map")
              _ -> Nothing

        stops tm = case monadOf proj tm of
          MProj q -> discards proj q == Just True
          _ -> True

        bindTo tm tr m p rest = do
          c <- meth tm "chain" (elems [tm, tr])
          pure (Bind c m p rest)
        bindF tm tr m f = do
          c <- meth tm "chain" (elems [tm, tr])
          pure $ case f of
            Lam [p] b -> Bind c m p b
            _ -> App c [m, f]

        -- `liftM2 f a b` runs b only when a succeeded, also where `<*>` collects the errors of both
        liftMonadic f xs _ = case xs of
          [] -> un "R10" "liftM of unknown type"
          _ -> go f xs
          where
            go g = \case
              [(x, tx)] -> do
                m <- meth tx "map" (elems [tx, res])
                pure (apLast m [g, x])
              (x, tx) : more -> do
                v <- fresh "x"
                rest <- go (app g [Local v]) more
                bindTo tx res x (PVar v) rest
              [] -> pure g

        container = \case
          CProj q -> un "R11" (s ++ " at " ++ snd q)
          COther n' -> un "R11" (s ++ " at " ++ n')
          _ -> un "R11" s

        traversal c tx xs = case c of
          CList -> (`app` xs) <$> meth res "traverse" (elems2 tx)
          CString -> two xs $ \f x -> (\m -> App m [f, toChars x]) <$> meth res "traverse" (elems2 tx)
          CMaybe -> two xs $ \f x -> do
            v <- fresh "value"
            o <- meth res "ok" (maybe [] pure (elemTy proj res))
            g <- meth res "map" (maybe [] (\b -> [b, maybeTy b]) (inner res))
            pure (Case x [ (PCon (builtinRef "Maybe" "Just") [PVar v], App g [builtin "Maybe" "Just", app f [Local v]]), (PCon (builtinRef "Maybe" "Nothing") [], App o [builtin "Maybe" "Nothing"]) ])
          CMap -> two xs $ \f x -> overMap False tx (\_ v -> applyLam f [v]) x
          -- `traverse f ( a, b )`: the first part stays
          CPair | TyCon _ [ta, tb] <- expand proj tx, Just tr <- elemTy proj res -> two xs $ \f x -> do
            (p, k, v) <- pairPat
            g <- meth res "map" [fromMaybe tb (elemTy proj tr), tr]
            let _ = ta
                e a b = App g [App (builtin "Tuple" "pair") [a], applyLam f [b]]
            pure (case x of { Tup [a, b] -> e a b; _ -> Case x [(p, e k v)] })
          CProj q | Just name <- memberName proj q "traverse", Just "Traversable" <- Just "Traversable" ->
            -- `mapM` has the variables of `traverse` in the same order
            genericCall cx pos (traverseKey q) (refIn cx (fst q) name) types xs
          _ -> container c
        maybeTy b = TyCon (NameRef (Just "GHC.Internal.Maybe") "Maybe" 0) [b]
        inner r = elemTy proj r >>= elemTy proj
        elems2 tx = case (elemTy proj tx, inner res) of { (Just a, Just b) -> [a, b]; _ -> [] }
        two xs f = case xs of
          g : x : rest -> (`app` rest) <$> f g x
          _ -> do
            missing <- mapM (const (fresh "v")) [length xs + 1 .. 2]
            case xs ++ map Local missing of
              [g, x] -> Lam (map PVar missing) <$> f g x
              _ -> un "R11" s

        effect k = if k `elem` ["traverse_", "for_", "sequenceA_"] then "forEachA" else "forEach"
        each key c tf tx xs = case c of
          CList -> (`app` xs) <$> forEach
          CString -> two xs $ \f x -> (\m -> App m [f, toChars x]) <$> forEach
          CMaybe -> two xs $ \f x -> do
            v <- fresh "value"
            o <- meth res "ok" [unit]
            g <- if resultIsUnit then pure Nothing else Just <$> meth res "map" []
            let run = app f [Local v]
            pure (Case x [ (PCon (builtinRef "Maybe" "Just") [PVar v], maybe run (\m -> App m [Lam [PWild] (Tup []), run]) g), (PCon (builtinRef "Maybe" "Nothing") [], App o [Tup []]) ])
          _ | Just list <- listOf' c -> two xs $ \f x -> (\m -> App m [f, list x]) <$> forEach
            | otherwise -> container c
          where
            stepRes = snd (splitFun tf)
            resultIsUnit = fmap nrOcc (tyHead =<< elemTy proj stepRes) `elem` [Just "Unit", Just "()"]
            forEach = meth res key (case (elemTy proj tx, elemTy proj stepRes) of { (Just a, Just b) -> [a, b]; _ -> [] })

        append tm
          | isStringTy proj tm || isListTy proj tm = pure (binary "++")
          | fmap nrOcc (tyHead (expand proj tm)) == Just "Ordering" = needs 2 $ \case
              [a, b] -> do
                o <- fresh "order"
                pure (Case a [(PCon (builtinRef "Basics" "EQ") [], b), (PVar o, Local o)])
              _ -> un "R12" s
          | otherwise = (`app` args) <$> monoidFn cx pos tm "append"

        stateLib m = case monadOf proj m of { MLib l | l `elem` ["State", "StateResult", "StateM"] -> Just l; _ -> Nothing }
        stateFn l f = Var (Ref ("T5." ++ l) (Just ("T5." ++ l)) f)
        noMonad r m w = case monadOf proj m of
          MNone k r' w' -> hole k r' (w ++ " in " ++ w') pos
          _ -> un r (w ++ " in another monad than State")

        -- an argument that Haskell would not evaluate after a failure must not be evaluated first
        strictly tm xs ok' = case monadOf proj tm of
          MLib l | l `elem` libUnitMonads, not (all harmless xs) -> do
            c <- meth tm "chain" []
            g <- fresh "func"
            m <- meth res "map" []
            case (args, xs) of
              (f : _, [x]) | s == "<*>" -> pure (Bind c f (PVar g) (App m [Local g, x]))
              (f : _, [x]) -> pure (Bind c f (PVar g) (App m [App (builtin "Basics" "always") [Local g], x]))
              _ -> ok'
          _ -> ok'


    tabled r = case tableRow cx (if isConName (nrOcc r) then "con" else "value") r ty of
      -- a row for String takes it as it is, a row for lists gets its characters
      Just row | any ((== "String") . coType) (rowConds row) -> shaped row args
               | otherwise -> convertCall cx pos types args (shaped row)
      Nothing
        | not (isConName (nrOcc r)), Just row <- tableRowWhen True cx "value" r ty, maybe False (uncurry (flip (converts proj))) types ->
            convertCall cx pos types args (shaped row)
        -- a Foldable that is not a list: the type's own function, or its elements as a list
        | foldable, Just t <- ty, (q, m) : _ <- [ (q, m) | a <- fst (splitFun t), CProj q <- [containerOf proj a], Just m <- [memberName proj q (nrOcc r)] ] ->
            pure (app (Var (refIn cx (fst q) m)) args)
        | foldable, Just t <- ty
        , (i, list, row) : _ <- [ (i, list, row) | (i, a) <- zip [0 :: Int ..] (fst (splitFun t)), containerOf proj a `notElem` [CList, CString], Just list <- [elements (containerOf proj a)], Just e <- [elemTy proj a]
                                                 , Just row <- [tableRow cx "value" r (Just (replaceArg i (listOf (if isCharTy proj e then TyOther else e)) t))] ] ->
            needs (i + 1) (\xs -> shaped row [ if j == i then list x else x | (j, x) <- zip [0 ..] xs ])
        | not (null (rowsFor (cxTable cx) (if isConName (nrOcc r) then "con" else "value") r)) ->
            un (fromMaybe "R12" (ruleOf r)) (nrOcc r ++ " at " ++ maybe "?" conditionText ty)
        | fmap (take 14) (nrMod r) == Just "Data.Map.Utils" -> un "R12" (nrOcc r)
        | otherwise -> case ruleOf r of
            Just rule -> un rule (nrOcc r)
            Nothing | primitive r -> un "A2" (primitiveKind r)
                    | otherwise -> un "-" ("library name " ++ fromMaybe "" (nrMod r) ++ "." ++ nrOcc r)
      where foldable = nrMod r == Just "GHC.Internal.Data.Foldable"
    elements c = case c of
      CMap -> Just (\x -> App (inMap "elems") [x])
      CSet -> Just (\x -> App (Var (Ref "T5.Set" (Just "T5.Set") "toList")) [x])
      CMaybe -> Just (\x -> App (Var (Ref "T5.Maybe" (Just "T5.Maybe") "toList")) [x])
      CProj q | Just m <- memberName proj q "foldr" -> Just (\x -> App (Var (refIn cx (fst q) m)) [Op "::", Lst [], x])
      _ -> Nothing
    conditionText t = let (as, res) = splitFun t in unwords (map (shortTy proj) (as ++ [res]))
    listOf a = TyCon (NameRef (Just "GHC.Types") "List" 0) [a]
    replaceArg i new t = let (as, r) = splitFun t in foldr TyFun r [ if j == i then new else a | (j, a) <- zip [0 ..] as ]

    shaped row xs = case (rowShape row, xs) of
      ("-", _) -> pure (app (Var (libRef row)) xs)
      ("flip1", f : as) -> (\g -> app (Var (libRef row)) (g : as)) <$> flipped f
      ("flip1", []) -> etaTo 1
      ("exists", x : as) -> pure (app (Bin "/=" (App (Var (libRef row)) [x]) (builtin "Maybe" "Nothing")) as)
      ("exists", []) -> etaTo 1
      ("swap", a : b : as) -> pure (app (Var (libRef row)) (b : a : as))
      ("swap", _) -> etaTo 2
      -- primitive arithmetic
      ("same", x : as) -> pure (app x as)
      ("same", []) -> pure (builtin "Basics" "identity")
      ("truth", x : as) -> pure (app (truth x) as)
      ('b' : 'i' : 'n' : ':' : o, a : b : as) -> pure (app (Bin o a b) as)
      ('c' : 'm' : 'p' : ':' : o, a : b : as) -> pure (app (bit (Bin o a b)) as)
      ('b' : 'i' : 't' : ':' : o, a : b : as)
        | Just x <- isBit a, Just y <- isBit b -> pure (app (bit (Bin o x y)) as)
        | otherwise -> pure (app (Var (libRef row)) (a : b : as))
      ('v' : 'i' : 'a' : ':' : f, x : as) -> let (m, k) = splitQual f in pure (app (App (Var (libRef row)) [App (builtin m k) [x]]) as)
      (shape, _) | take 4 shape `elem` ["bin:", "cmp:", "bit:"] -> etaTo 2
                 | take 4 shape == "via:" || shape == "truth" -> etaTo 1
                 | otherwise -> un "-" ("unknown shape " ++ shape)

    flipped = \case
      Lam [p, q] b -> pure (Lam [q, p] b)
      f -> do
        x <- fresh "x"
        acc <- fresh "acc"
        pure $ Lam [PVar x, PVar acc] $ case f of
          Op o -> Bin o (Local acc) (Local x)
          _ -> app f [Local acc, Local x]

    -- R21, with R7's condition: the default is evaluated only when Haskell would evaluate it. A default that etaTo let bound
    -- (`given`, of `maybe (error ..) f` with two arguments) is not harmless: R28 may delay it, and an argument is computed (T5-E1)
    elimMaybe d f m
      | eagerOk d = pure (App (builtin "Maybe" "withDefault") [d, if isBuiltin "identity" f then m else App (builtin "Maybe" "map") [f, m]])
      | otherwise = do
          v <- fresh "value"
          pure (Case m [(PCon (builtinRef "Maybe" "Just") [PVar v], app f [Local v]), (PCon (builtinRef "Maybe" "Nothing") [], d)])
    defaultMaybe d m
      | eagerOk d = pure (App (builtin "Maybe" "withDefault") [d, m])
      | otherwise = do
          v <- fresh "value"
          pure (Case m [(PCon (builtinRef "Maybe" "Just") [PVar v], Local v), (PCon (builtinRef "Maybe" "Nothing") [], d)])


-- | A default that may be computed where Haskell would not compute it: harmless, and not a value that etaTo let bound.
eagerOk :: Exp -> Bool
eagerOk d = harmless d && case d of { Local l -> locBase l /= "given"; _ -> True }


-- | Comparisons of primitive numbers are 1 or 0; `isTrue#` takes that back, and then nothing of it is left.
bit, truth :: Exp -> Exp
bit c = If c (Num "1") (Num "0")
truth x = fromMaybe (Bin "/=" x (Num "0")) (isBit x)

isBit :: Exp -> Maybe Exp
isBit = \case
  If c (Num "1") (Num "0") -> Just c
  _ -> Nothing


-- | A call whose last argument may be long: `f a <| case ...`.
apLast :: Exp -> [Exp] -> Exp
apLast f as = case reverse as of
  x : before | large x -> Bin "<|" (app f (reverse before)) x
  _ -> app f as
  where large = \case { Case _ _ -> True; If {} -> True; Let _ _ -> True; Bind {} -> True; Lam _ _ -> True; _ -> False }


-- | The same for a function that may lack its last argument.
partialLast :: Exp -> [Exp] -> Exp
partialLast f as = if length as == 2 || length as == 1 then apLast f as else app f as



-- MONADS (R9, R10, R18)


-- | A function of the monad that the type belongs to, for the given element types (empty: not known; they are needed
-- only where the function is a parameter).
method :: Cx -> Pos -> Ty -> String -> [Ty] -> Tr Exp
method cx pos mt k es = methodAs cx pos mt k (methodTy (cxProj cx) mt k es)


methodAs :: Cx -> Pos -> Ty -> String -> Maybe Ty -> Tr Exp
methodAs cx pos mt k full = case monadOf proj mt of
  -- `*>` of the instance (R18): it goes on only after a success, or it collects the errors of both
  m | k == "andDo", stops m || collects m -> do
        x <- fresh "x"
        y <- fresh "y"
        if stops m
          then (\c -> Lam [PVar x, PVar y] (Bind c (Local x) PWild (Local y))) <$> methodAs cx pos mt "chain" Nothing
          else (\c v -> Lam [PVar x, PVar y] (App c [Lam [PWild, PVar v] (Local v), Local x, Local y])) <$> methodAs cx pos mt "map2" Nothing <*> fresh "v"
  MProj q | Just n <- memberName proj q (if k == "forEachA" && discards proj q /= Just False then "forEach" else k) -> pure (Var (refIn cx (fst q) n))
          | otherwise -> hole Unmapped "R10" (k ++ " of " ++ snd q ++ ", which has no such instance") pos
  MLib l -> pure (libMethod l k)
  MVar f | Just g <- cxGen cx, f `elem` gnVars g -> maybe (hole Unmapped "R18" ("type of " ++ k ++ " unknown") pos) (parameter cx k) full
         | otherwise -> hole Unmapped "R18" ("monad variable " ++ f) pos
  MNone kind r w -> hole kind r (k ++ " in " ++ w) pos
  where
    proj = cxProj cx
    stops = \case { MLib _ -> True; MProj q -> discards proj q == Just True; _ -> False }
    collects = \case { MProj q -> discards proj q /= Just True; _ -> False }


-- | R18: a class function at one type is one parameter.
parameter :: Cx -> String -> Ty -> Tr Exp
parameter cx k ty = do
  st <- get
  let t = deepExpand (cxProj cx) ty
  case [ l | (k', t', l) <- stParams st, k' == k, tyKey t' == tyKey t ] of
    l : _ -> pure (Local l)
    [] -> do
      l <- fresh k
      modify' (\s -> s { stParams = (k, t, l) : stParams s })
      pure (Local l)


monoidFn :: Cx -> Pos -> Ty -> String -> Tr Exp
monoidFn cx pos t k
  | isStringTy proj t = pure (case k of { "append" -> Op "++"; "empty" -> Str ""; _ -> builtin "String" "concat" })
  | isListTy proj t = pure (case k of { "append" -> Op "++"; "empty" -> Lst []; _ -> builtin "List" "concat" })
  | otherwise = case expand proj t of
      -- a pair of monoids: each part with its own (T5-E1: Type.Extract.extractTransitive)
      TyCon c [a, b] | nrOcc c `elem` ["Tuple2", "(,)"], k == "append" -> do
        fa <- monoidFn cx pos a k
        fb <- monoidFn cx pos b k
        a1 <- fresh "a"
        b1 <- fresh "b"
        a2 <- fresh "a"
        b2 <- fresh "b"
        pure (Lam [PTup [PVar a1, PVar b1], PTup [PVar a2, PVar b2]] (Tup [app fa [Local a1, Local a2], app fb [Local b1, Local b2]]))
      TyVar v | Just g <- cxGen cx, nrOcc v `elem` gnVars g -> maybe (hole Unmapped "R18" (k ++ " of unknown type") pos) (parameter cx k) (methodTy proj t k [])
      TyCon c _ | r : _ <- rowsFor (cxTable cx) "monoid" c -> pure (Var (Ref (joined r) (Just (joined r)) k))
                | Just m <- lookup (containerOf proj t) [(CMap, "T5.Map"), (CSet, "T5.Set")] ->
                    pure (Var (Ref m (Just m) (case k of { "append" -> "union"; "concat" -> "unions"; _ -> k })))
                | otherwise -> hole Unmapped "R12" (k ++ " at " ++ nrOcc c) pos
      _ -> hole Unmapped "R12" (k ++ " at an unknown type") pos
  where
    proj = cxProj cx
    joined r = fst (rowFirmiana r)


-- | `f <$> a <*> b`. The operators' own types say what the actions are.
applicativeChain :: Cx -> Pos -> Exp -> [(Exp, Maybe (Ty, Ty))] -> Tr Exp
applicativeChain cx pos f steps = case mapM step steps of
  Just ss -> applicativeSteps cx pos f ss
  Nothing -> hole Unmapped "R10" "applicative chain of unknown type" pos
  where
    step (x, types) = case splitFun . fst <$> types of
      Just (_ : m : _, res) | Just a <- elemTy (cxProj cx) m, Just b <- elemTy (cxProj cx) res -> Just (x, m, a, b)
      _ -> Nothing


-- | The steps: the action, its type, its element, and the element that is left after it.
applicativeSteps :: Cx -> Pos -> Exp -> [(Exp, Ty, Ty, Ty)] -> Tr Exp
applicativeSteps cx pos f steps = case steps of
  [(x, m, a, b)] -> (\g -> apLast g [f, x]) <$> method cx pos m "map" [a, b]
  (x, m, a, b) : more -> case monadOf (cxProj cx) m of
    MLib l | l `elem` libUnitMonads, not (all (\(y, _, _, _) -> harmless y) more) -> chained f steps
    MVar _ -> do
      g <- method cx pos m "map" [a, b]
      foldSteps (App g [f, x]) more
    _ -> do
      o <- method cx pos m "ok" [TyFun a b]
      foldSteps (App o [f]) steps
  [] -> pure f
  where
    foldSteps = \cases
      e [] -> pure e
      e ((x, m, a, b) : more) -> do
        g <- method cx pos m "andMap" [a, b]
        foldSteps (Bin "|>" e (App g [x])) more
    -- a step that is not evaluated unless the ones before it succeeded
    chained g = \case
      [(x, m, a, b)] -> (\h -> apLast h [g, x]) <$> method cx pos m "map" [a, b]
      (x, m, a, b) : more -> do
        c <- method cx pos m "chain" [a, b]
        v <- fresh "x"
        Bind c x (PVar v) <$> chained (app g [Local v]) more
      [] -> pure g


-- | R9.
doBlock :: Cx -> Env -> [ExprLStmt GhcPs] -> Pos -> Tr Exp
doBlock cx env0 stmts pos = case doMonad proj (hmHie (cxMod cx)) stmts of
  Nothing -> probeStmts cx env0 stmts >> hole Unmapped "R9" "do block of an unknown monad" pos
  Just (t, source) -> case monadOf proj t of
    MNone k r w -> probeStmts cx env0 stmts >> hole k r ("do block in " ++ w) pos
    MVar v | maybe True (notElem v . gnVars) (cxGen cx) -> probeStmts cx env0 stmts >> hole Unmapped "R18" ("do block in the monad variable " ++ v) pos
    m -> go m t (if source == FromLast then elemTy proj t else Nothing) env0 (map unLoc stmts)
  where
    proj = cxProj cx
    go m t b env = \case
      [LastStmt _ e _ _] -> expr cx env e
      -- the parser does not tell the last statement from the others
      [BodyStmt _ e _ _] -> expr cx env e
      BodyStmt _ e _ _ : ss -> do
        c <- chain t b e
        e' <- expr cx env e
        Bind c e' PWild <$> go m t b env ss
      BindStmt _ p e : ss -> do
        c <- chain t b e
        e' <- expr cx env e
        (p', sub, decs) <- pattern cx p
        rest <- letIn decs <$> go m t b (Map.union sub env) ss
        if irrefutable (siblings cx) p'
          then pure (Bind c e' p' rest)
          else do
            x <- fresh "x"
            other <- case m of
              MLib "Maybe" -> pure (builtin "Maybe" "Nothing")
              MLib "List" -> pure (Lst [])
              _ -> hole Unmapped "R9" "refutable pattern in a do block" (posOf (locA (getLoc p)))
            Bind c e' (PVar x) <$> matchOne cx (Local x) p' rest other
      LetStmt _ bs : ss -> localBinds cx env bs (\env' -> go m t b env' ss)
      _ -> hole Unmapped "R9" "do statement form" pos
    chain t b e = method cx pos t "chain" (case (elemTy proj =<< exprType proj (hmHie (cxMod cx)) e, b) of { (Just a, Just b') -> [a, b']; _ -> [] })


-- | R18: a call of a function that takes class functions as parameters.
genericCall :: Cx -> Pos -> QName -> Ref -> Maybe (Ty, Ty) -> [Exp] -> Tr Exp
genericCall cx pos q r types args
  | Just g <- cxGen cx, gnSelf g == q = pure (app (Var (selfRef r)) args)
  | otherwise = case (Map.lookup q (cxGenerics cx), types) of
      (Just (Right ps), Just (inst, poly)) -> do
        -- HIE files share types that differ only in the names of their variables: the order tells which is which
        let names = if take 12 (snd q) == "traverse of " then (if withFunction poly then ["f", "a", "b"] else ["f", "b"]) else   -- `sequence` has no `a`
                        Map.findWithDefault [] q (prSigVars (cxProj cx))
            -- from the end: a method has the variable of its class before its own
            s = Map.fromList [ (Map.findWithDefault v v (Map.fromList (zip (reverse (bound poly)) (reverse names))), t) | (v, t) <- Map.toList (matchTy (cxProj cx) poly inst) ]
        fs <- forM ps $ \(k, t) ->
          let t' = subst s t
              at = snd (splitFun t')
          in if k `elem` ["append", "empty", "concat"] then (if varAt at then methodOfMonoid k t' at else monoidFn cx pos at k)
             else methodAs cx pos at k (Just t')
        pure (app (Var r) (fs ++ args))
      (Just (Left w), _) -> hole Unmapped "R18" w pos
      _ -> hole Unmapped "R18" "call of a generic function at an unknown type" pos
  where
    varAt = \case { TyVar _ -> True; _ -> False }
    bound = \case { TyForall v t -> nrOcc v : bound t; TyQual _ t -> bound t; _ -> [] }
    withFunction = \case { TyForall _ t -> withFunction t; TyQual _ t -> withFunction t; TyFun (TyFun _ _) _ -> True; _ -> False }
    methodOfMonoid k _ at = monoidFn cx pos at k


selfRef :: Ref -> Ref
selfRef r = r { refHome = "$self" }


-- | The key of the `traverse` of an instance in 'cxGenerics'.
traverseKey :: QName -> QName
traverseKey (m, t) = (m, "traverse of " ++ t)


-- | MagicHash names: Stage A2 confines what works on memory to the kernel modules; numbers have rules.
primitive :: NameRef -> Bool
primitive r = take 1 (reverse (nrOcc r)) == "#" || maybe False (\m -> take 8 m == "GHC.Prim") (nrMod r)


primitiveKind :: NameRef -> String
primitiveKind r
  | nrOcc r == "coerce" = "coerce"
  | any (`isIn` nrOcc r) ["Addr", "Array", "State#", "RealWorld", "touch", "catch", "MutVar", "raise", "keepAlive"] = "address primitive " ++ nrOcc r
  | otherwise = "arithmetic primitive " ++ nrOcc r
  where isIn x y = any (\i -> take (length x) (drop i y) == x) [0 .. length y - length x]


shortTy :: Project -> Ty -> String
shortTy p t
  | isStringTy p t = "String"
  | otherwise = maybe "_" nrOcc (tyHead (expand p t))


-- | R15: the characters of a String, where Haskell uses it as a list and Firmiana has no String function for it.
toChars, fromChars :: Exp -> Exp
toChars = \case
  App (Var (Ref "String" _ "fromList")) [x] -> x
  Str "" -> Lst []
  x -> App (builtin "String" "toList") [x]
fromChars = \case
  App (Var (Ref "String" _ "toList")) [x] -> x
  Lst [] -> Str ""
  x -> App (builtin "String" "fromList") [x]


data Dir = ToList | FromList
  deriving (Eq)


-- | Does an instance of the declared type have a String where the declared type has a list of a type variable?
converts :: Project -> Ty -> Ty -> Bool
converts p = go
  where
    go poly inst = case (poly, inst) of
      (TyForall _ a, _) -> go a inst
      (TyQual _ a, _) -> go a inst
      (_, TyForall _ b) -> go poly b
      (_, TyQual _ b) -> go poly b
      (TyFun a b, TyFun c d) -> go a c || go b d
      _ | listOfVar p poly -> isStringTy p inst
      (TyCon _ as, TyCon _ bs) | length as == length bs -> or (zipWith go as bs)
      (TyApp _ as, TyCon _ bs) | length as <= length bs -> or (zipWith go as (drop (length bs - length as) bs))
      _ -> False


listOfVar :: Project -> Ty -> Bool
listOfVar _ = \case
  TyCon c [TyVar _] -> nrOcc c `elem` ["List", "[]"]
  TyApp (TyVar _) [TyVar _] -> True
  _ -> False


-- | A value whose Haskell type is an instance of the declared type, converted between String and the list that the
-- generic function works on.
convert :: Cx -> Pos -> Dir -> Ty -> Ty -> Exp -> Tr Exp
convert cx pos dir poly inst e
  | not (converts p poly inst) = pure e
  | listOfVar p poly = pure (if dir == ToList then toChars e else fromChars e)
  | otherwise = case (poly, inst) of
      (TyForall _ a, _) -> convert cx pos dir a inst e
      (TyQual _ a, _) -> convert cx pos dir a inst e
      (_, TyForall _ b) -> convert cx pos dir poly b e
      (_, TyQual _ b) -> convert cx pos dir poly b e
      (TyFun {}, TyFun {}) -> do
        let (as, r) = splitFun poly
            (bs, t) = splitFun inst
            k = if converts p r t then length as else last (0 : [ i | (i, True) <- zip [1 ..] (zipWith (converts p) as bs) ])
        xs <- mapM (const (fresh "x")) [1 .. k]
        ys <- sequence [ convert cx pos (if dir == ToList then FromList else ToList) a b (Local x) | (x, a, b) <- zip3 xs as bs ]
        b <- if k == length as then convert cx pos dir r t (app e ys) else pure (app e ys)
        pure (Lam (map PVar xs) b)
      (TyCon c [a], TyCon _ [b])
        | nrOcc c `elem` ["List", "[]"] -> within (builtin "List" "map") a b
        | nrOcc c == "Maybe" -> within (builtin "Maybe" "map") a b
      (TyApp (TyVar _) [a], TyCon c [b]) | nrOcc c `elem` ["List", "[]"] -> within (builtin "List" "map") a b
      (TyCon _ [a, b], TyCon d [a', b']) | nrOcc d `elem` ["Tuple2", "(,)"] -> do
        f <- function a a'
        g <- function b b'
        pure (App (builtin "Tuple" "mapBoth") [f, g, e])
      _ -> hole Unmapped "R15" "String used as a list: inside another type" pos
  where
    p = cxProj cx
    within m a b = (\f -> App m [f, e]) <$> function a b
    function a b
      | not (converts p a b) = pure (builtin "Basics" "identity")
      | listOfVar p a = pure (builtin "String" (if dir == ToList then "toList" else "fromList"))
      | otherwise = do
          x <- fresh "x"
          Lam [PVar x] <$> convert cx pos dir a b (Local x)


-- | A call of a generic function at String: arguments and result converted.
convertCall :: Cx -> Pos -> Maybe (Ty, Ty) -> [Exp] -> ([Exp] -> Tr Exp) -> Tr Exp
convertCall cx pos types args call = case types of
  Just (inst, poly) | converts p poly inst ->
    let (as, r) = splitFun poly
        (bs, t) = splitFun inst
        whole = converts p r t
        need = if whole then length as else last (0 : [ i | (i, True) <- zip [1 ..] (zipWith (converts p) as bs) ])
    in do
      extra <- mapM (const (fresh "v")) [length args + 1 .. need]
      let args' = args ++ map Local extra
      converted <- sequence [ convert cx pos ToList a b x | (x, a, b) <- zip3 args' as bs ]
      e <- call (converted ++ drop (length as) args')
      e' <- if whole && length args' == length as then convert cx pos FromList r t e else pure e
      pure (if null extra then e' else Lam (map PVar extra) e')
  _ -> call args
  where p = cxProj cx


literal :: Cx -> LHsExpr GhcPs -> HsLit GhcPs -> Tr Exp
literal cx e = \case
  HsChar _ c -> pure (Chr c)
  HsCharPrim _ c -> pure (Chr c)
  HsString _ s -> stringLiteral cx e (unpackFS s)
  HsInt _ i -> pure (Num (show (il_value i)))
  HsStringPrim {} -> hole Unmapped "A2" "address literal" (exprAt e)
  l | Just n <- primInteger l -> pure (number (exprType (cxProj cx) (hmHie (cxMod cx)) e >>= sizedModule (cxProj cx)) n)
    | otherwise -> hole Unmapped "A2" "arithmetic literal of a type without a rule" (exprAt e)


-- | `3#`, `3##`, `3#Word8`: the value; its type follows from the use, as for every Elm literal.
primInteger :: HsLit GhcPs -> Maybe Integer
primInteger = \case
  HsIntPrim _ n -> Just n
  HsWordPrim _ n -> Just n
  HsInt8Prim _ n -> Just n
  HsInt16Prim _ n -> Just n
  HsInt32Prim _ n -> Just n
  HsInt64Prim _ n -> Just n
  HsWord8Prim _ n -> Just n
  HsWord16Prim _ n -> Just n
  HsWord32Prim _ n -> Just n
  HsWord64Prim _ n -> Just n
  _ -> Nothing


-- | A literal is read as an Int first: a larger one is written as the Int with the same bits.
number :: Maybe String -> Integer -> Exp
number sized n
  | n > 9223372036854775807 = App (builtin (fromMaybe "Word64" sized) "fromInt") [number Nothing (n - 18446744073709551616)]
  | n == -9223372036854775808 = Bin "-" (Num "-9223372036854775807") (Num "1")
  | otherwise = Num (show n)


overLiteral :: Cx -> LHsExpr GhcPs -> OverLitVal -> Tr Exp
overLiteral cx e v = case v of
  HsIntegral i -> case ty of
    Just t | numType (cxProj cx) t == Just NInteger -> pure (bigLiteral (il_value i))
           | isJust (numType (cxProj cx) t) -> pure (number (sizedModule (cxProj cx) t) (il_value i))
           | TyVar _ <- t -> pure (Num (show (il_value i)))       -- `Num i`: Firmiana has `number` (R18)
           -- a whole number that the 32 bits hold exactly is the same Float of 64 bits (the ribbon width of renderPretty)
           | shortTy (cxProj cx) t == "Float", abs (il_value i) <= 16777216 -> pure (Num (show (il_value i)))
           | otherwise -> hole Unmapped "R14" ("literal at " ++ shortTy (cxProj cx) t) (exprAt e)
    Nothing -> hole Unmapped "R14" "literal of unknown type" (exprAt e)
  HsFractional f | Just t <- ty, shortTy (cxProj cx) t /= "Double" -> hole Unmapped "R14" ("literal at " ++ shortTy (cxProj cx) t) (exprAt e)
                 | otherwise -> pure (Num (showRational f))
  HsIsString _ s -> stringLiteral cx e (unpackFS s)
  where
    ty = exprType (cxProj cx) (hmHie (cxMod cx)) e


showRational :: FractionalLit -> String
showRational f = show (fromRational (rationalFromFractionalLit f) :: Double)


-- | Overloaded. The compiler's own texts (names, String, Utf8) are types of their own over String (decision 7): their modules have
-- `ascii` for the literals.
stringLiteral :: Cx -> LHsExpr GhcPs -> String -> Tr Exp
stringLiteral cx e s = case exprType (cxProj cx) (hmHie (cxMod cx)) e of
  Nothing -> pure (Str s)
  Just t | isStringTy (cxProj cx) t -> pure (Str s)
         | otherwise -> case shortTy (cxProj cx) t of
             n | Just c <- tyHead (expand (cxProj cx) t), Just m <- nrMod c, (m, nrOcc c) `elem` textTypes -> pure (App (Var (refIn cx m "ascii")) [Str s])
               | Just c <- tyHead (expand (cxProj cx) t), r : _ <- rowsFor (cxTable cx) "literal" c -> pure (App (Var (libRef r)) [Str s])
               | otherwise -> hole Unmapped "R13" ("string literal at " ++ n) (exprAt e)



-- | The modules that a quoter can come from. The type of a quasiquote is not always in the HIE file; its module says it as well.
quoterHomes :: HMod -> RdrName -> [String]
quoterHomes m n = [ home | L _ i <- hsmodImports (hmAst m), let home = moduleNameString (unLoc (ideclName i)), home `elem` map fst textTypes, named i home ]
  where
    named i home = case n of
      Qual q _ -> moduleNameString q == maybe home (moduleNameString . unLoc) (ideclAs i)
      _ -> ideclQualified i == NotQualified


-- | A literal of such a type as a pattern: through the constructors of the kernel modules.
textPattern :: Cx -> String -> String -> Pat
textPattern cx m s = case m of
  "Data.Utf8" -> PCon (refIn cx m "Utf8") [PStr s]
  "String" -> PCon (refIn cx m "String") [PStr s]
  _ -> PCon (refIn cx m "Name") [PCon (Ref "Compiler.String" (Just "Compiler.String") "String") [PStr s]]


textTypes :: [QName]
textTypes = [ (m, "Name") | m <- ["AST.Prim.Name", "AST.Prim.Module", "AST.Prim.Operator", "AST.Prim.TypeName"] ] ++ [("String", "String"), ("Data.Utf8", "Utf8")]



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
      PView v ts -> (PView x [ (substE (Map.singleton (locId v) (Local x)) e, q) | (e, q) <- ts ], Map.map (substE (Map.singleton (locId v) (Local x))) s, map (substDec v x) ds)
      _ -> (PAs p' x, s, ds)
  ListPat _ ps | isString -> do
                   (qs, s, ds) <- patterns cx ps
                   p <- characters (qs ++ [PStr ""])
                   pure (p, s, ds)
               | otherwise -> many PLst ps
  TuplePat _ ps Boxed -> many tupP ps
  TuplePat _ ps Unboxed
    | or [ fmap nrOcc (tyHead t) == Just "State#" | L lp _ <- ps, t : _ <- [typesAt (hmHie (cxMod cx)) (posOf (locA lp))] ] ->
        mapM_ (pattern cx) ps >> un "A2" "unboxed tuple with State#"
    | otherwise -> many tupP ps
  ConPat { pat_con = c, pat_args = args } -> case args of
    InfixCon _ _ | occS (unLoc c) == ":" -> do
      (ps, s, ds) <- patterns cx (consChain top)
      p <- if isString then characters ps else pure (foldr1 PCons ps)
      pure (p, s, ds)
    _ -> constructor c args
  LitPat _ (HsChar _ c) -> ok (PChr c)
  LitPat _ (HsString _ s) -> ok (stringAt (unpackFS s))
  LitPat _ (HsCharPrim _ c) -> ok (PChr c)
  LitPat _ lit | Just n <- primInteger lit -> literalAt n
               | otherwise -> un "A2" "address literal in a pattern"
  NPat _ (L _ (OverLit _ v)) neg _ -> case v of
    HsIntegral i | maybe False (\t -> shortTy (cxProj cx) t `elem` ["Int", "Int64"] || isJust (sizedModule (cxProj cx) t)) ty || null tys ->
                     literalAt (if isJust neg then negate (il_value i) else il_value i)
                 | (numType (cxProj cx) =<< ty) == Just NInteger -> do
                     x <- fresh "number"
                     ok (PView x [(Bin "==" (Local x) (bigLiteral (if isJust neg then negate (il_value i) else il_value i)), PCon (builtinRef "Basics" "True") [])])
                 | otherwise -> un "R14" ("literal pattern at " ++ maybe "?" (shortTy (cxProj cx)) ty)
    HsIsString _ s -> ok (stringAt (unpackFS s))
    _ -> un "R14" "fractional literal pattern"
  SplicePat _ (HsQuasiQuote _ n _) -> pending "R13" ("quasiquote [" ++ occS n ++ "| in a pattern")
  ViewPat {} -> un "-" "view pattern"
  LazyPat {} -> un "R7" "lazy pattern"
  _ -> un "A2" "unboxed sum or splice pattern"
  where
    pos = posOf (locA l)
    ok p = pure (p, Map.empty, [])
    un r w = (\i -> (PHole i, Map.empty, [])) <$> issue Unmapped r w pos
    pending r w = (\i -> (PHole i, Map.empty, [])) <$> issue Pending r w pos
    tys = typesAt (hmHie (cxMod cx)) pos
    ty = case tys of { t : _ -> Just t; _ -> Nothing }
    isString = maybe False (isStringTy (cxProj cx)) ty
    stringAt s = case tyHead . expand (cxProj cx) =<< ty of
      Just c | Just m <- nrMod c, (m, nrOcc c) `elem` textTypes -> textPattern cx m s
      _ -> PStr s
    many f ps = (\(qs, s, ds) -> (f qs, s, ds)) <$> patterns cx ps

    -- R15: the characters of a String, then its rest
    characters = \case
      [] -> pure (PStr "")
      [rest] -> pure rest
      c : cs -> (\r t -> consView t c r) <$> characters cs <*> fresh "text"

    -- Elm's number patterns are for Int: at a sized type the test is on its value
    literalAt n = case sizedModule (cxProj cx) =<< ty of
      Nothing -> ok (PNum (show n))
      Just m -> do
        x <- fresh "number"
        ok (PView x [(App (Var (Ref m (Just m) "toInt")) [Local x], PNum (show (if n > 9223372036854775807 then n - 18446744073709551616 else n)))])
    substDec v x = \case
      Destr p e -> Destr p (substE (Map.singleton (locId v) (Local x)) e)
      d -> d

    constructor c args = case resolve cx c of
      RProj q _ | Just ps <- Map.lookup q (prPatSyns (cxProj cx)) -> case args of
        PrefixCon _ as | length as == length (psVars ps) -> do
          (p, s, ds) <- pattern (synContext cx ps) (psPat ps)
          (as', subs, decs) <- patterns cx as
          let vars = Map.fromList (zip (map (locId . locOf (synContext cx ps)) (psVars ps)) as')
              bound = [ locId v | v <- patVars p ]
              put = \case { PVar v -> Map.findWithDefault (PVar v) (locId v) vars; x -> x }
          if Map.null s && null ds && all (`elem` bound) (Map.keys vars)
            then pure (mapP put p, subs, decs)
            else un "-" ("pattern synonym with a record pattern: " ++ snd q)
        _ -> un "-" ("form of a pattern synonym: " ++ snd q)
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
        -- `I# x`, `W8# x`: the number itself
        (n, PrefixCon _ [p]) | r' : _ <- rowsFor (cxTable cx) "con" r, rowShape r' == "same", last n == '#' -> pattern cx p
        -- an empty Map: the only node that the interface shows
        ("Tip", _) -> do
          x <- fresh "dict"
          let m = if maybe False ((== "Data.Set") . take 8) (nrMod r) then "T5.Set" else "T5.Map"
          ok (PView x [(App (Var (Ref m (Just m) "null")) [Local x], PCon (builtinRef "Basics" "True") [])])
        _ | Just row <- tableRow cx "con" r Nothing, PrefixCon _ ps <- args -> many (PCon (libRef row)) ps
          | Just row <- tableRow cx "con" r Nothing, InfixCon a b <- args -> many (PCon (libRef row)) [a, b]
          | Just rule <- ruleOf r -> un rule ("pattern " ++ nrOcc r)
          | primitive r -> un "A2" (primitiveKind r)
          | otherwise -> un "-" ("library constructor " ++ fromMaybe "" (nrMod r) ++ "." ++ nrOcc r)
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
            pure $ case p' of
              PWild -> (s, ds, [])
              PVar v -> (Map.insert (locId v) sel (Map.map (substE (Map.singleton (locId v) sel)) s), map (substSel v sel) ds, [])
              _ | irrefutable (siblings cx) p' -> (s, Destr p' sel : ds, [])
                -- R6: a test on the field
                | otherwise -> (s, ds, [(sel, p')])
          let tests = concat [ t | (_, _, t) <- rs ]
              whole | not (null tests) = case wrap x of { PCon c _ -> PCon c [PView x tests]; _ -> PView x tests }
                    | all (\(s, ds, _) -> isWildR (s, ds)) rs && all (\(_, p) -> isWild p) nps = wrapWild wrap x
                    | otherwise = wrap x
          pure (whole, Map.unions [ s | (s, _, _) <- rs ], concat [ ds | (_, ds, _) <- rs ])
    isWildR (s, ds) = Map.null s && null ds
    isWild (L _ p) = case p of { WildPat _ -> True; _ -> False }
    wrapWild wrap x = case wrap x of { PCon c _ -> PCon c [PWild]; _ -> PWild }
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
        If (Bin o (Local y) n) p q | y == x, not (Set.member x (locals p) || Set.member x (locals q)) -> If (Bin o s n) p q
        Case (Local y) as | y == x, not (any (Set.member x . locals . snd) as) -> bitCase (Case s as)
        Case (App f [Local y]) as | y == x, harmlessHead f, not (any (Set.member x . locals . snd) as) -> Case (App f [s]) as
        _ | not (x `Set.member` locals b), harmless s -> b
          | otherwise -> letIn [Fun x Nothing [] s] b


-- | `case a ==# b of { 1# -> x; _ -> y }`: an `if` again.
bitCase :: Exp -> Exp
bitCase = \case
  Case x as | Just c <- isBit x -> case as of
    [(PNum "1", a), (_, b)] -> If c a b
    [(PNum "0", a), (_, b)] -> If c b a
    _ -> Case x as
  e -> e


harmlessHead :: Exp -> Bool
harmlessHead = \case { Var _ -> True; _ -> False }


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
  rows <- forM alts $ \a -> do
    (ps, sub, decs) <- patterns cx (alPats a)
    pure (MRow ps sub decs (\s k -> rhs cx (Map.union s env) (alRhs a) k) (altPos [a]) True)
  complete <- pure (completed cx alts)
  -- an alternative without variables may be needed in several places: it is translated once and named
  shared <- forM (zip [0 :: Int ..] rows) $ \(i, r) ->
    if i > 0 && all (null . patVars) (rwPats r) && null (rwDecs r) && Map.null (rwSub r)
      then do
        k <- freshId
        b <- rwBody r Map.empty k
        if usesHop k b || size b <= 4 then pure (r, Nothing) else do
          l <- fresh "otherwise"
          pure (r { rwBody = \_ _ -> pure (App (Local l) [Tup []]) }, Just (l, b))
      else pure (r, Nothing)
  cols <- mapM (alignStrings (fresh "text")) (columns (map (rwPats . fst) shared))
  let rows' = [ (fst r) { rwPats = ps } | (r, ps) <- zip shared (columns' (length rows) cols) ]
  e <- matchRows cx subjects (if complete then closeLast rows' else rows') [] [] h
  pure (foldr named e [ x | (_, Just x) <- shared ])
  where
    columns rows = [ map (!! i) rows | i <- [0 .. length subjects - 1] ]
    columns' n cols = [ map (!! i) cols | i <- [0 .. n - 1] ]
    closeLast rows = case reverse rows of
      r : before -> reverse (r { rwPats = map (const PWild) (rwPats r) } : before)
      [] -> []
    -- in place when it is used once, or a local function
    named (l, b) e = case length (filter (== Local l) (universe e)) of
      0 -> e
      1 -> putIn l b e
      _ -> mkLet [Fun l Nothing [PTup []] b] e
    putIn l b = go
      where go = \case { App (Local x) [Tup []] | x == l -> b; e -> mapE go e }


-- | Do the alternatives name every pattern synonym of a COMPLETE pragma? Then the last one needs no test.
completed :: Cx -> [Alt] -> Bool
completed cx alts = case mapM syn alts of
  Just ss@((_, all') : _) -> not (null all') && all (`elem` map fst ss) all'
  _ -> False
  where
    syn a = case alPats a of
      [L _ ConPat { pat_con = c, pat_args = PrefixCon _ [] }]
        | RProj q _ <- resolve cx c, Just ps <- Map.lookup q (prPatSyns (cxProj cx)) -> Just (snd q, psComplete ps)
      _ -> Nothing


-- | An alternative whose patterns are translated. The body gets what the variables stand for, and where to go on when
-- its guards fail.
data MRow = MRow
  { rwPats :: [Pat]
  , rwSub :: Env
  , rwDecs :: [Dec]
  , rwBody :: Env -> Int -> Tr Exp
  , rwPos :: Pos
  , rwSplit :: Bool              -- ^ not yet split over the rows after it
  }


-- | The place of an alternative that cannot be reached, when the one before it has variables and so cannot be `_`.
unreachable :: Int
unreachable = minBound


-- | The value is known to match `context` (empty: nothing is known) and none of `before`.
matchRows :: Cx -> [Exp] -> [MRow] -> [Pat] -> [[Pat]] -> Int -> Tr Exp
matchRows cx subjects rows0 context before h = do
  arms <- go [] rows0
  let pats = map fst arms
      complete = not (null arms) && exhaustive sib pats
      -- what is left cannot occur: the value is known to look otherwise
      impossible = not (null context) && not (useful sib (before ++ pats) context)
      arms' | complete = arms
            | impossible, (ps, b) : others <- reverse arms, null (concatMap patVars ps) = reverse ((map (const PWild) ps, b) : others)
            | impossible = arms ++ [(map (const PWild) subjects, Hop unreachable)]
            | otherwise = arms ++ [(map (const PWild) subjects, Hop h)]
  pure $ case arms' of
    [(ps, b)] | Just s <- bindAll ps -> substE s b
    _ -> Case (tupE subjects) [ (if all (== PWild) ps then PWild else tupP ps, b) | (ps, b) <- arms' ]
  where
    sib = siblings cx

    go _ [] = pure []
    go seen (r : rest)
      | not (useful sib seen outer) = go seen rest
      | otherwise = do
          let later = [ map (fst . splitViews) (rwPats x) | x <- rest ]
          supply <- mapM (const (fresh "part")) [1 .. 2 * size' outer]
          let (outer', _) = foldl (\(done, ns) (p, i) -> let (p', ns') = nameParts ns p [ qs !! i | qs <- later, and (zipWith overlap outer qs) ] in (done ++ [p'], ns'))
                                  ([], supply) (zip outer [0 ..])
          b0 <- arm (before ++ seen) outer' (r { rwPats = outer' }) tests rest
          let b = if rwSplit r then b0 else substHop unreachable (Hop h) b0
              used = locals b
              prune = mapP (\case
                PVar l | l `elem` supply, not (l `Set.member` used) -> PWild
                PAs p l | l `elem` supply, not (l `Set.member` used) -> p
                p -> p)
          if usesHop unreachable b
            -- a guard that fails hands over to rows that look closer and have variables: the guard goes into each of
            -- them, then nothing is left over
            then go seen (concat [ if and (zipWith overlap outer (map (fst . splitViews) (rwPats o))) then [r { rwPats = zipWith meet (rwPats r) (rwPats o), rwSplit = False }, o] else [o] | o <- rest ])
            else ((map prune outer', b) :) <$> go (seen ++ [outer]) rest
      where (outer, tests) = let xs = map splitViews (rwPats r) in (map fst xs, concatMap snd xs)

    size' :: [Pat] -> Int
    size' = sum . map patSize
    patSize p = 1 + case p of { PCon _ ps -> size' ps; PTup ps -> size' ps; PLst ps -> size' ps; PCons a b -> size' [a, b]; PAs q _ -> patSize q; _ -> 0 }

    -- what happens when the outer patterns match: the row itself, then the later rows that can still match. Those whose
    -- outer patterns match whatever this one's do are looked at together, on the parts they test
    arm known outer r tests rest = do
      let (aligned, others) = takeAligned outer [ x | x <- rest, and (zipWith overlap outer (map (fst . splitViews) (rwPats x))) ]
          final k = if null others then pure (Hop h) else matchRows cx subjects others outer known h >>= \e -> pure (substHop k (Hop h) e)
          -- tests on the subject itself are written as those of the later rows, so that equal ones are seen to be equal
          own = fromMaybe Map.empty (foldl (\m (q, subject) -> m >>= align subject q q) (Just Map.empty) (zip outer subjects))
          self = Inner [ (substE own t, substP own q) | (t, q) <- tests ] (rwSub r) (rwDecs r) (rwBody r)
      k <- freshId
      e <- inner (self : aligned) (map rwPos (r : rest)) k
      if usesHop k e then (\fb -> resolveHop k fb e) =<< final k else pure e

    takeAligned outer = \case
      x : more | (qs, ts) <- unzip' (map splitViews (rwPats x))
               , Just s <- foldl (\m (q, p, subject) -> m >>= align subject q p) (Just Map.empty) (zip3 qs outer subjects) ->
                   let (as, os) = takeAligned outer more
                       ren = substE s
                   in (Inner [ (ren t, substP s q) | (t, q) <- ts ] (Map.union s (Map.map ren (rwSub x))) (map (onDec ren) (rwDecs x)) (rwBody x) : as, os)
      xs -> ([], xs)
    unzip' xs = (map fst xs, concatMap snd xs)
    onDec f = \case { Destr p e -> Destr p (f e); Fun l t ps e -> Fun l t ps (f e) }

    -- rows that all match outside: the first one whose tests and guards hold
    inner [] _ k = pure (Hop k)
    inner rows@(Inner ts sub decs body : more) ps k
      | null ts = do
          j <- freshId
          b <- letIn decs <$> body sub j
          if usesHop j b then (\fb -> resolveHop j fb b) =<< inner more (drop 1 ps) k else pure b
      | otherwise = do
          -- up to the first row without tests every row says something about the parts; that one is the default
          let (tested, others0) = span (not . null . inTests) rows
              -- unless a later row looks at the same parts: then all rows are needed to see that they are complete
              again = or [ t `elem` [ u | x <- tested, (u, _) <- inTests x ] | x <- drop 1 others0, (t, _) <- inTests x ]
              others = if again then [] else others0
              taken = if again then rows else tested ++ take 1 others
              parts = nub [ t | x <- taken, (t, _) <- inTests x ]
              asRow x p = MRow [ fromMaybe PWild (lookup t (inTests x)) | t <- parts ] (inSub x) (inDecs x) (inBody x) p True
          cols <- mapM (alignStrings (fresh "text")) [ [ rwPats (asRow x (0, 0, 0, 0)) !! i | x <- taken ] | i <- [0 .. length parts - 1] ]
          j <- freshId
          e <- matchRows cx parts [ (asRow x p) { rwPats = map (!! i) cols } | (i, (x, p)) <- zip [0 ..] (zip taken (ps ++ repeat (0, 0, 0, 0))) ] [] [] j
          if usesHop j e then (\fb -> resolveHop j fb e) =<< inner (drop 1 others) (drop (length taken) ps) k else pure e

    bindAll ps = Map.unions <$> sequence [ bind s p | (s, p) <- zip subjects ps ]
    bind s = \case
      PWild -> Just Map.empty
      PVar v -> Just (Map.singleton (locId v) s)
      _ -> Nothing


data Inner = Inner { inTests :: [(Exp, Pat)], inSub :: Env, inDecs :: [Dec], inBody :: Env -> Int -> Tr Exp }


-- | One pattern against one value, with its tests: `other` must be small, it may be needed several times.
matchOne :: Cx -> Exp -> Pat -> Exp -> Exp -> Tr Exp
matchOne cx e p body other = do
  let (outer, tests) = splitViews p
      tested = foldr (\(t, q) rest -> rest >>= \b -> matchOne cx t q b other) (pure body) tests
  b <- tested
  pure $ case outer of
    PVar v | Local _ <- e -> substE (Map.singleton (locId v) e) b
           | [Case (App f [Local x]) as] <- [b], x == v, harmlessHead f, not (any (Set.member v . locals . snd) as) -> Case (App f [e]) as
           | otherwise -> letIn [Fun v Nothing [] e] b
    _ | irrefutable (siblings cx) outer -> letIn [Destr outer e] b
      | otherwise -> bitCase (Case e [(outer, b), (PWild, other)])


altPos :: [Alt] -> Pos
altPos as = case [ posOf (locA l) | Alt (L l _ : _) _ <- as ] of { p : _ -> p; [] -> (0, 0, 0, 0) }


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
        matchOne cx e' p' inner (Hop k)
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
    decs0 <- fmap concat $ forM (zip bindings pats) $ \(L l b, mp) -> case (b, mp) of
      (FunBind { fun_id = n, fun_matches = mg }, _) -> do
        (ps, e) <- equations cx env' mg (nameAt n)
        unconsNote cx (occS (unLoc n)) (nameAt n) e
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
    (decs, e) <- untied decs0 <$> body env'
    tied <- forM (knots decs) $ \l -> issue Unmapped "R20" ("recursive value " ++ locBase l) (bindPos bindings)
    let (e', spread) = sinkAll decs e
    forM_ spread $ \l -> note "R7" ("delayed: " ++ locBase l ++ " is needed in some branches only") (bindPos bindings)
    -- what is not mapped must stay visible also when nothing here uses the binding
    let lost = [ i | Destr (PHole i) _ <- decs ] ++ tied
    pure (case lost of { i : _ -> App (Hole i) [e']; [] -> e' })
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



-- LIST COMPREHENSIONS (R20)


listComp :: Cx -> Env -> [ExprLStmt GhcPs] -> Pos -> Tr Exp
listComp cx env stmts pos
  | ofChars = fromChars <$> go env (map unLoc stmts)
  | otherwise = go env (map unLoc stmts)
  where
    ty = exprType (cxProj cx) (hmHie (cxMod cx))
    ofChars = or [ maybe False (isCharTy (cxProj cx)) (ty e) | L _ (LastStmt _ e _ _) <- stmts ]

    go en = \case
      [LastStmt _ e _ _] -> (\x -> Lst [x]) <$> expr cx en e
      BodyStmt _ g _ _ : ss -> (\c e -> If c e (Lst [])) <$> expr cx en g <*> go en ss
      LetStmt _ bs : ss -> localBinds cx en bs (\en' -> go en' ss)
      BindStmt _ p xs : ss -> do
        xs' <- (if maybe False (isStringTy (cxProj cx)) (ty xs) then toChars else id) <$> expr cx en xs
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
      | otherwise = do
          x <- fresh "x"
          Lam [PVar x] <$> matchOne cx (Local x) p b other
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
typ cx vars = typWith cx vars []


-- | With type variables added at the end: eta expansion of a synonym (`type M = State S`).
typWith :: Cx -> Map.Map String String -> [Typ] -> LHsType GhcPs -> Tr Typ
typWith cx vars extra top@(L l t0) = case t0 of
  HsParTy _ a | not (null extra) -> typWith cx vars extra a
  _ | not (null extra), not (isApplied t0) -> un "R18" "eta reduced synonym of an unknown form"
  HsTyVar {} -> applied top []
  HsAppTy {} -> applied top []
  HsFunTy _ _ a b -> TFun <$> typ cx vars a <*> typ cx vars b
  HsListTy _ a | isCharTy (cxProj cx) (hsTy (cxMod cx) (unLoc a)) -> pure (TCon (builtinRef "String" "String") [])
               | otherwise -> (\x -> TCon (builtinRef "List" "List") [x]) <$> typ cx vars a
  HsTupleTy _ _ as -> tupT <$> mapM (typ cx vars) as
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
    isApplied t = case t of { HsTyVar {} -> True; HsAppTy {} -> True; _ -> False }
    applied (L lh h) args = case h of
      HsAppTy _ f a -> applied f (a : args)
      HsParTy _ f -> applied f args
      HsTyVar _ _ n
        | not (isConName s) && s /= "()" -> if null args && null extra then pure (TVar (Map.findWithDefault (mangle s) s vars)) else
            if maybe False (elem s . gnVars) (cxGen cx) && null extra
              then pure (TVar (appliedVar cx s (map (deepExpand (cxProj cx) . hsTy (cxMod cx) . unLoc) args)))
              else mapM_ (typ cx vars) args >> un "R18" "type variable applied to a type"
        | otherwise -> case resolve cx n of
            RProj q r
              | given < need q -> mapM_ (typ cx vars) args >> un "R18" "partially applied type"
              | otherwise -> TCon r { refName = typeName cx q } . (++ extra) <$> mapM (typ cx vars) args
            RLib r -> library r args
            _ -> un "-" ("type without a HIE entry: " ++ s)
        where s = occS (unLoc n)
      HsListTy {} -> mapM_ (typ cx vars) args >> typ cx vars (L lh h)
      _ -> un "R18" "applied type form"
      where given = length args + length extra
    need q = case (Map.lookup q (prTypes (cxProj cx)), Map.lookup q (prSyns (cxProj cx))) of
      (Just t, _) -> length (tiVars t)
      (_, Just (vs, _)) -> length vs + fromMaybe 0 (synArity (cxProj cx) q)
      _ -> 0
    library r args = case nrOcc r of
      -- R22: the inner monad decides
      "StateT" | _ : inner : _ <- args -> do
        as <- (++ extra) <$> sequence [ typ cx vars a | (i, a) <- zip [0 :: Int ..] args, i /= 1 ]
        let mt = TyCon r [TyOther, hsTy (cxMod cx) (unLoc inner), TyOther]
        case monadOf (cxProj cx) mt of
          MLib "State" -> pure (TCon (library' "State") as)
          MLib "StateResult" -> do
            e <- case tyArgs (expand (cxProj cx) (hsTy (cxMod cx) (unLoc inner))) of
              e : _ -> typOfTy cx vars pos e
              [] -> un "R22" "StateT over Either without an error type"
            pure (TCon (library' "StateResult") (take 1 as ++ [e] ++ drop 1 as))
          -- what the store holds; for a variable monad, which can only be the type checker's, the variable stands for that
          MLib "StateM" -> do
            d <- case expand (cxProj cx) (hsTy (cxMod cx) (unLoc inner)) of
              TyCon _ [d] -> typOfTy cx vars pos d
              TyVar v -> pure (TVar (nrOcc v))
              _ -> un "R22" "StateT over the type checker's monad"
            pure (TCon (library' "StateM") (take 1 as ++ [d] ++ drop 1 as))
          MNone k r' w -> THole <$> issue k r' ("type " ++ w) pos
          _ -> un "R22" "type StateT"
      "State" | Just m <- nrMod r, take 13 m == "Control.Monad" -> TCon (library' "State") . (++ extra) <$> mapM (typ cx vars) args
      _ -> do
       as <- (++ extra) <$> mapM (typ cx vars) args
       case rowsFor (cxTable cx) "type" r of
        -- `(,) a` in an eta reduced synonym
        _ | take 5 (nrOcc r) == "Tuple" || take 2 (nrOcc r) == "(,", length as >= 2 -> pure (tupT as)
        row : _ -> pure (TCon (libRef row) (keyed row as))
        [] | nrOcc r `elem` ["Unit", "()"] -> pure (TTup [])
           | nrOcc r `elem` ["Size", "Vertex", "Key"], TyCon c [] <- expand (cxProj cx) (TyCon r []), nrOcc c == "Int" -> pure (TCon (builtinRef "Basics" "Int") [])
           | Just rule <- ruleOf r -> un rule ("type " ++ nrOcc r)
           | primitive r -> un "A2" (primitiveKind r)
           | otherwise -> un "-" ("library type " ++ fromMaybe "" (nrMod r) ++ "." ++ nrOcc r)


    library' n = Ref ("T5." ++ n) (Just ("T5." ++ n)) n


-- | IntMap and IntSet are a Map and a Set with Int as the key.
keyed :: Row -> [Typ] -> [Typ]
keyed row as = if rowShape row == "key" then TCon (builtinRef "Basics" "Int") [] : as else as


-- | R18: `f (List b)` is one type variable.
appliedVar :: Cx -> String -> [Ty] -> String
appliedVar cx f as = mangle (f ++ concatMap (tyWord name) as)
  where
    -- a Map of the project beside the Map of the library: two types, two names
    name c = case qname c of
      Just q | Map.member q (prTypes (cxProj cx)), nrOcc c `elem` ["Map", "Set", "List", "Maybe", "Either"] -> filter (/= '.') (fst q) ++ typeName cx q
             | otherwise -> typeName cx q
      Nothing -> nrOcc c


-- | A type from the HIE file. Only for types that the source does not write.
typOfTy :: Cx -> Map.Map String String -> Pos -> Ty -> Tr Typ
typOfTy cx vars pos = go . deepExpandLib
  where
    go t = case t of
      TyVar v -> pure (TVar (Map.findWithDefault (mangle (nrOcc v)) (nrOcc v) vars))
      TyApp (TyVar f) as | maybe False (elem (nrOcc f) . gnVars) (cxGen cx) -> pure (TVar (appliedVar cx (nrOcc f) (map (deepExpand proj) as)))
      TyFun a b -> TFun <$> go a <*> go b
      TyForall _ u -> go u
      TyQual _ u -> go u
      _ | isStringTy proj t -> pure (TCon (builtinRef "String" "String") [])
      TyCon c as
        | nrOcc c == "[]" -> go (TyCon c { nrOcc = "List" } as)
        | take 5 (nrOcc c) == "Tuple" || take 2 (nrOcc c) == "(," -> tupT <$> mapM go as
        | nrOcc c `elem` ["Unit", "()"] -> pure (TTup [])
        | MLib l <- monadOf proj t, l == "State" -> case as of
            [s, a] -> lib l <$> mapM go [s, a]
            [s, _, a] -> lib l <$> mapM go [s, a]
            _ -> no
        | Just q <- qname c, Map.member q (prTypes proj) || Map.member q (prSyns proj) -> TCon (refIn cx (fst q) (typeName cx q)) <$> mapM go as
        | row : _ <- rowsFor (cxTable cx) "type" c -> TCon (libRef row) . keyed row <$> mapM go as
      _ -> no
      where
        no = THole <$> issue Unmapped "R18" ("type of a class function: " ++ showTy t) pos
        lib l = TCon (Ref ("T5." ++ l) (Just ("T5." ++ l)) l)
    proj = cxProj cx
    deepExpandLib t = t


-- | A top level signature. `Ord a` renames the variable to `comparable` (the user's form); `Eq` and `Show` disappear;
-- `Num a` becomes `number`; the classes of R18 are parameters; any other class is a hole, which stands for the whole type.
-- Also returned: the new names of the variables.
signature :: Cx -> LHsSigType GhcPs -> Tr (Typ, Map.Map String String)
signature cx (L _ s) = go [] (sig_body s)
  where
    go ctx t = case unLoc t of
      HsForAllTy _ _ b -> go ctx b
      HsQualTy _ c b -> go (ctx ++ unLoc c) b
      _ -> do
        bad <- fmap concat $ forM ctx $ \c -> case constraint c of
          Just (k, _) | k `elem` ["Eq", "Ord", "Show", "Num"] || k `elem` higherKinded -> pure []
          Just (k, _) -> (: []) <$> issue Unmapped "R18" ("constraint " ++ k) (posOf (locA (getLoc c)))
          Nothing -> (: []) <$> issue Unmapped "R18" "constraint form" (posOf (locA (getLoc c)))
        -- the keys of a Map are comparable also where Haskell does not ask for it (`Map.singleton`, `Map.filter`)
        let ords = Set.toList (Set.fromList ([ v | c <- ctx, Just ("Ord", v) <- [constraint c] ] ++ keyVars (cxProj cx) (hsTy (cxMod cx) (unLoc t))))
            nums = Set.toList (Set.fromList [ v | c <- ctx, Just ("Num", v) <- [constraint c] ])
            vars = Map.fromList (zip ords (numbered "comparable") ++ zip nums (numbered "number"))
        t' <- typ cx vars t
        pure (case bad of { i : _ -> THole i; [] -> t' }, vars)
    numbered w = w : [ w ++ show i | i <- [1 :: Int ..] ]
    constraint (L _ c) = case c of
      HsAppTy _ (L _ (HsTyVar _ _ k)) (L _ (HsTyVar _ _ v)) -> Just (occS (unLoc k), occS (unLoc v))
      HsParTy _ x -> constraint x
      _ -> Nothing



-- DECLARATIONS


-- | A translated declaration and where it starts and ends in the source.
data Emitted = Emitted
  { emTop :: Top
  , emIssues :: [Issue]
  , emPos :: Pos
  , emImplicit :: Bool          -- ^ exported although no export list names it: what an instance becomes
  }


issuesOf :: [Emitted] -> [Issue]
issuesOf = concatMap emIssues


type Sigs = Map.Map String (LHsSigType GhcPs)


-- | R18: the parameters for class functions that a generic function gets, in order.
genericParams :: Cx -> QName -> Either String [(String, Ty)]
genericParams cx q@(m, f) = case found of
  Just act ->
    let (_, st) = runState act (St (-1) Set.empty [])
    in Right [ (k, t) | (k, t, _) <- reverse (stParams st) ]
  Nothing -> Left ("generic function without a definition: " ++ m ++ "." ++ f)
  where
    decls = hsmodDecls (hmAst (cxMod cx))
    found = listToMaybe $
      [ () <$ genericFun cx q vs mg (nameAt n) (const (pure Nothing))
      | L _ (ValD _ FunBind { fun_id = n, fun_matches = mg }) <- decls, occS (unLoc n) == f, Just cs <- [Map.lookup q (prGenerics (cxProj cx))], let vs = map snd cs ]
      ++ [ () <$ genericFun cx q ["f"] mg (nameAt n) (const (pure Nothing))
         | ((m', t), cs) <- Map.toList (prInstances (cxProj cx)), m' == m, traverseKey (m', t) == q, Just ms <- [Map.lookup "Traversable" cs], Just (n, mg) <- [lookup "traverse" ms] ]


-- | Equations of a generic function: the class functions come first. The type is made by the caller, who knows the
-- context in which type variables are applied.
genericFun :: Cx -> QName -> [String] -> Matches -> Pos -> (Cx -> Tr (Maybe (Typ, Map.Map String String))) -> Tr (Maybe Typ, [Pat], Exp)
genericFun cx0 q vs mg pos sig = do
  modify' (\s -> s { stParams = [] })
  (ps, e) <- equations cx Map.empty mg pos
  params <- reverse . stParams <$> get
  t <- sig cx
  t' <- case t of
    Nothing -> pure Nothing
    Just (u, vars) -> do
      ts <- mapM (\(_, ty, _) -> typOfTy cx vars pos ty) params
      pure (Just (foldr TFun u ts))
  let ls = [ l | (_, _, l) <- params ]
      self = \case
        Var r | refHome r == "$self" -> app (Var r { refHome = "" }) (map Local ls)
        App (Var r) as | refHome r == "$self" -> App (Var r { refHome = "" }) (map Local ls ++ map self as)
        x -> mapE self x
  pure (t', map PVar ls ++ ps, self e)
  where cx = cx0 { cxGen = Just (Gen q (nub vs)) }


-- | R15: a recursion that takes one character at a time copies the rest of the String each time, unless the compiler
-- shares it: reported, so that it can be looked at.
unconsNote :: Cx -> String -> Pos -> Exp -> Tr ()
unconsNote cx n pos e
  | n `Set.member` cxRecursive cx, any isUncons (universe e) = note "R15" ("recursion over String.uncons, which copies the rest (quadratic): " ++ n) pos
  | otherwise = pure ()


translateDecls :: Cx -> [Emitted]
translateDecls cx = concatMap one decls
  where
    decls = hsmodDecls (hmAst (cxMod cx))
    m = hmName (cxMod cx)
    proj = cxProj cx
    sigs = Map.fromList [ (occS (unLoc n), hswc_body t) | L _ (SigD _ (TypeSig _ ns t)) <- decls, n <- ns ] :: Sigs

    one (L l d) =
      let (tops, st) = runState (declaration d) (St (-1) Set.empty [])
      in [ Emitted t (Set.toList (Set.union (stIssues st) (endless t))) pos implicit | t <- tops ]
      where
        pos = posOf (locA l)
        -- infinite lists that nothing has cut
        endless = \case
          TopFun _ _ _ e -> Set.fromList [ i | App (Hole i) [Str _, _] <- universe e ]
          _ -> Set.empty
        implicit = case d of { InstD {} -> True; _ -> False }
        un r w = (\i -> [TopHole i]) <$> issue Unmapped r w pos

        declaration = \case
          TyClD _ dd@DataDecl {} -> dataDecl dd
          TyClD _ SynDecl { tcdLName = n, tcdTyVars = vs, tcdRhs = t } -> do
            let missing = fromMaybe 0 (synArity proj (m, occS (unLoc n)))
                given = tyVars vs
                extra = take missing [ v | v <- [ [c] | c <- ['a' .. 'z'] ], v `notElem` given ]
            t' <- typWith cx Map.empty (map TVar extra) t
            pure [TopAlias (typeName cx (m, occS (unLoc n))) (given ++ extra) t']
          TyClD _ ClassDecl { tcdLName = n } -> un "R18" ("class " ++ occS (unLoc n))
          TyClD _ _ -> un "R18" "type family"
          ValD _ FunBind { fun_id = n, fun_matches = mg } -> do
            let name = topName proj m (occS (unLoc n))
                q = (m, occS (unLoc n))
                sig c = maybe (pure Nothing) (fmap Just . signature c) (Map.lookup (occS (unLoc n)) sigs)
            (t, ps, e) <- case Map.lookup q (prGenerics proj) of
              Just cs -> case Map.lookup q (cxGenerics cx) of
                Just (Left w) -> do
                  i <- issue Unmapped "R18" w pos
                  _ <- genericFun cx q (map snd cs) mg (nameAt n) sig
                  pure (Just (THole i), [], Tup [])
                _ -> genericFun cx q (map snd cs) mg (nameAt n) sig
              Nothing -> do
                (ps, e) <- equations cx Map.empty mg (nameAt n)
                t <- fmap fst <$> sig cx
                pure (if Set.member q (prLate proj) then (TFun (TTup []) <$> t, PTup [] : ps, e) else (t, ps, e))
            unconsNote cx (occS (unLoc n)) (nameAt n) e
            pure [TopFun name t ps e]
          ValD _ PatBind {} -> un "R7" "top level pattern binding"
          ValD _ _ -> pure []             -- a pattern synonym is expanded where it is used
          InstD _ (ClsInstD _ i) -> instanceDecl i
          InstD _ _ -> un "R18" "family instance"
          DerivD {} -> un "R17" "standalone deriving"
          ForD {} -> un "FFI" "foreign declaration"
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
              isAlias = maybe False tiAlias (Map.lookup (m, n) (prTypes proj))
              classes = [ c | HsTyVar _ _ c' <- map unLoc (derivedClasses defn), let c = occS (unLoc c') ]
          forM_ classes $ \c -> case c of
            "Eq" -> pure ()
            "Ord" | length cons > 1, or [ length fs > 1 | L _ c' <- cons, Just fs <- [ciFields' c'] ] -> () <$ issue Unmapped "R17" "derived Ord over constructors with records" pos
                  -- a derived `compare` has Haskell's order for Bool, Order and Maybe, not for Result and records
                  | Just (_, ts) <- Map.lookup (m, n) (prFieldTys proj), w : _ <- [ w | Just w <- map (unordered proj) ts, w `notElem` ["Bool", "Ordering", "Unit", "()"] ] ->
                      () <$ issue Unmapped "R17" ("derived Ord over " ++ w) pos
                  | otherwise -> pure ()
            "Show" -> note "R16" "deriving Show dropped" pos
            -- their functions are translated where they are used
            _ | c `elem` ["Enum", "Bounded"] -> note "R17" ("deriving " ++ c ++ " dropped") pos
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
                [ ordMember name vs b | L _ (InstD _ (ClsInstD _ i)) <- decls, Just (c, t, _) <- [instanceHead i], c == "Ord", t == n, L _ b <- toList (cid_binds i) ]
              -- a data type without constructors (a phantom tag) has no Elm form: one constructor that cannot be applied
              let cs' = if null cs then [(name, [TCon (builtinRef "Basics" "Never") []])] else cs
              -- the fields of a record in their order
              byFields <- case cons of
                [L _ c] | "Ord" `elem` classes, Just fs@(_ : _ : _) <- ciFields' c -> Just . (: []) <$> compareFields name vs (Ref "" Nothing (conName cx (m, conOcc c))) (map fieldName fs)
                _ -> pure Nothing
              pure [TopType name vs cs' [ "compare" | "Ord" `elem` classes, Nothing <- [byFields] ] (fromMaybe [] byFields ++ members)]

        ciFields' = \case { ConDeclH98 { con_args = as } -> conFieldNames as; _ -> Nothing }
        conOcc = \case { ConDeclH98 { con_name = c } -> occS (unLoc c); _ -> "" }

        compareFields name vs con fs = do
          a <- fresh "a"
          b <- fresh "b"
          let self = TCon (Ref "" Nothing name) (map TVar vs)
              go = \case
                [f] -> pure (on' f)
                f : more -> do
                  o <- fresh "order"
                  rest <- go more
                  pure (Case (on' f) [(PCon (builtinRef "Basics" "EQ") [], rest), (PVar o, Local o)])
                [] -> pure (builtin "Basics" "EQ")
              on' f = App (builtin "Basics" "compare") [Get (Local a) f, Get (Local b) f]
          e <- go fs
          pure (Member "compare" (TFun self (TFun self (TCon (builtinRef "Basics" "Order") []))) [PCon con [PVar a], PCon con [PVar b]] e)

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

        instanceDecl i = case instanceHead i of
          Just ("Ord", t, _) | Just ti <- Map.lookup (m, t) (prTypes proj), not (tiAlias ti) -> pure []
                             | otherwise -> probeMethods i >> un "R17" "Ord instance away from its type"
          Just ("Eq", _, _) | all structural (toList (cid_binds i)), not (null (cid_binds i)) -> pure []
                            | otherwise -> probeMethods i >> un "R17" "hand written Eq instance"
          Just ("Show", _, _) -> probeMethods i >> un "R16" "Show instance"
          Just (c, t, as) | c `elem` ["Functor", "Applicative", "Monad", "Foldable", "Traversable"], Map.member (m, t) (prMembers proj) ->
                              concat <$> mapM (instanceMethod (m, t) as) (toList (cid_binds i))
                          | otherwise -> probeMethods i >> un "R25" ("instance " ++ c)
          Nothing -> un "R25" "instance form"
        -- `C a b == C c d = b == d && a == c` is what `==` does in Firmiana
        structural (L _ b) = case b of
          FunBind { fun_id = n, fun_matches = mg }
            | occS (unLoc n) == "==", [L _ (Match { m_pats = [p1, p2], m_grhss = GRHSs { grhssGRHSs = [L _ (GRHS _ [] e)], grhssLocalBinds = EmptyLocalBinds _ } })] <- unLoc (mg_alts mg)
            , Just (c1, vs1) <- flat (unLoc p1), Just (c2, vs2) <- flat (unLoc p2), c1 == c2, Just [_] <- fmap tiCons (Map.lookup (m, c1) (prCons proj) >>= \c -> Map.lookup (ciType c) (prTypes proj))
            , Just es <- equal e -> sort es == sort (zip vs1 vs2)
            -- on a newtype: `x == y = S.equal (coerce x) (coerce y)`
            | occS (unLoc n) == "==", [L _ (Match { m_pats = [L _ (VarPat _ x), L _ (VarPat _ y)], m_grhss = GRHSs { grhssGRHSs = [L _ (GRHS _ [] e)], grhssLocalBinds = EmptyLocalBinds _ } })] <- unLoc (mg_alts mg)
            , Just es <- equal e -> es == [(occS (unLoc x), occS (unLoc y))]
          _ -> False
        flat = \case
          ParPat _ p -> flat (unLoc p)
          ConPat { pat_con = c, pat_args = PrefixCon _ ps } -> (,) (occS (unLoc c)) <$> mapM (\case { L _ (VarPat _ v) -> Just (occS (unLoc v)); _ -> Nothing }) ps
          _ -> Nothing
        -- the parser does not know the precedence: the chain is taken apart
        equal e = mapM (\case
          [L _ (HsVar _ x), L _ (HsVar _ o), L _ (HsVar _ y)] | occS (unLoc o) == "==" -> Just (occS (unLoc x), occS (unLoc y))
          [L _ (HsApp _ (L _ (HsApp _ (L _ (HsVar _ f)) (L _ (HsVar _ x)))) (L _ (HsVar _ y)))] | occS (unLoc f) `elem` ["equal", "eqCursor"] -> Just (occS (unLoc x), occS (unLoc y))
          [L _ (HsApp _ (L _ (HsApp _ (L _ (HsVar _ f)) x)) y)] | occS (unLoc f) == "equal", Just x' <- coerced x, Just y' <- coerced y -> Just (x', y')
          _ -> Nothing) (conjuncts (chainOf e))
        coerced (L _ e) = case e of
          HsPar _ x -> coerced x
          HsApp _ (L _ (HsVar _ f)) (L _ (HsVar _ x)) | occS (unLoc f) == "coerce" -> Just (occS (unLoc x))
          _ -> Nothing
        chainOf x@(L _ e) = case e of
          HsPar _ y -> chainOf y
          OpApp _ a o b -> chainOf a ++ [o] ++ chainOf b
          _ -> [x]
        conjuncts es = case break (\case { L _ (HsVar _ o) -> occS (unLoc o) == "&&"; _ -> False }) es of
          (a, _ : more) -> a : conjuncts more
          (a, []) -> [a]
        probeMethods i = forM_ (toList (cid_binds i)) $ \(L _ b) -> case b of
          FunBind { fun_id = n, fun_matches = mg } -> () <$ equations cx Map.empty mg (nameAt n)
          _ -> pure ()

        -- R25: a method is a function of the module
        instanceMethod q as (L _ b) = case b of
          FunBind { fun_id = n, fun_matches = mg } -> do
            args <- mapM (typ cx Map.empty) as
            let name k = fromMaybe k (memberName proj q k)
                taken = [ v | TVar v <- args ]
                fresh' = [ v | v <- [ [c] | c <- ['a' .. 'z'] ], v `notElem` taken ]
                (a, b', c) = case fresh' of { x : y : z : _ -> (TVar x, TVar y, TVar z); _ -> (TVar "a", TVar "b", TVar "c") }
                t x = TCon (Ref "" Nothing (typeName cx q)) (args ++ [x])
                plain k ty = do
                  (ps, e) <- equations cx Map.empty mg (nameAt n)
                  pure [TopFun (name k) (Just ty) ps e]
                order = TCon (builtinRef "List" "List")
            case occS (unLoc n) of
              "fmap" | [L _ (Match { m_pats = [], m_grhss = GRHSs { grhssGRHSs = [L _ (GRHS _ [] (L _ (HsVar _ f)))] } })] <- unLoc (mg_alts mg)
                     , occS (unLoc f) `elem` ["liftM", "liftA"] -> un "R25" ("fmap = " ++ occS (unLoc f))
                     | otherwise -> plain "map" ((a `TFun` b') `TFun` (t a `TFun` t b'))
              "pure" | Just o <- aliasOf (fromMaybe Map.empty (Map.lookup q (prInstances proj))) "ok", memberName proj q "ok" == Just o -> pure []
                     | otherwise -> plain "ok" (a `TFun` t a)
              "return" -> pure []
              "<*>" -> do
                (ps, e) <- equations cx Map.empty mg (nameAt n)
                -- the value comes first, for `|>`
                (ps', e') <- case ps of
                  f : x : more -> pure (x : f : more, e)
                  [] | Lam [PVar f, PVar x] b <- e -> pure ([PVar x, PVar f], b)
                  _ -> do
                    x <- fresh "value"
                    f <- fresh "func"
                    pure ([PVar x, PVar f], app (if null ps then e else Lam ps e) [Local f, Local x])
                pure [TopFun (name "andMap") (Just (t a `TFun` (t (a `TFun` b') `TFun` t b'))) ps' e']
              ">>=" -> plain "chain" (t a `TFun` ((a `TFun` t b') `TFun` t b'))
              "liftA2" -> plain "map2" ((a `TFun` (b' `TFun` c)) `TFun` (t a `TFun` (t b' `TFun` t c)))
              "foldr" -> plain "foldr" ((a `TFun` (b' `TFun` b')) `TFun` (b' `TFun` (t a `TFun` b')))
              "foldl" -> plain "foldl" ((b' `TFun` (a `TFun` b')) `TFun` (b' `TFun` (t a `TFun` b')))
              k | k `elem` ["foldr1", "foldl1"] -> plain k ((a `TFun` (a `TFun` a)) `TFun` (t a `TFun` a))
                | k == "toList" -> plain k (t a `TFun` order [a])
                | k == "length" -> plain k (t a `TFun` TCon (builtinRef "Basics" "Int") [])
                | k == "null" -> plain k (t a `TFun` TCon (builtinRef "Basics" "Bool") [])
                | k `elem` ["*>", "<*", ">>", "<$"] -> do
                    _ <- equations cx Map.empty mg (nameAt n)
                    [] <$ note "R25" (k ++ " of the instance dropped: its uses are written with chain or andMap") (nameAt n)
                | k == "traverse" -> do
                    -- the class's own variables: f, a and b
                    let sig g = pure (Just ((TVar "a" `TFun` TVar (appliedVar cx (gnVars' g) [tv "b"])) `TFun` (tn (TVar "a") `TFun` TVar (appliedVar cx (gnVars' g) [here (tv "b")])), Map.empty))
                        gnVars' g = case cxGen g of { Just (Gen _ (v : _)) -> v; _ -> "f" }
                        tv v = TyVar (NameRef Nothing v 0)
                        here x = TyCon (NameRef (Just m) (snd q) 0) [x]
                        tn x = TCon (Ref "" Nothing (typeName cx q)) (args ++ [x])
                    (ty, ps, e) <- genericFun cx (traverseKey q) ["f"] mg (nameAt n) sig
                    pure [TopFun (name "traverse") ty ps e]
                | otherwise -> equations cx Map.empty mg (nameAt n) >> un "R25" ("method " ++ k)
          _ -> un "R25" "instance method form"

    tyVars :: LHsQTyVars GhcPs -> [String]
    tyVars vs = [ case unLoc v of { UserTyVar _ _ n -> mangle (occS (unLoc n)); KindedTyVar _ _ n _ -> mangle (occS (unLoc n)) } | v <- hsQTvExplicit vs ]


-- | R11: the functions over lists that a monad of the project needs, for those names that some module uses. Their loops
-- are in T5.Monad. Each follows the last instance of its type.
derivedDecls :: Cx -> Set.Set (String, String) -> [Emitted] -> [Emitted]
derivedDecls cx used emitted = concatMap (\(e, next) -> e : concat [ functions q e | q <- own, lastOf q e next ]) (zip emitted (map Just (drop 1 emitted) ++ [Nothing]))
  where
    proj = cxProj cx
    m = cxHome cx
    own = [ q | q <- Map.keys (prMembers proj), fst q == m ]
    namesOf q = [ n | Just n <- [memberName proj q "map", memberName proj q "andMap", memberName proj q "chain"] ]
    isOf q e = case emTop e of { TopFun n _ _ _ -> n `elem` namesOf q && emImplicit e; _ -> False }
    lastOf q e _ = isOf q e && emPos e == maximum [ emPos x | x <- emitted, isOf q x ] && lastAt e
    lastAt e = case [ emTop x | x <- emitted, emPos x == emPos e ] of { [] -> True; xs -> emTop e == last xs }

    wanted q k = case memberName proj q k of { Just n -> (m, n) `Set.member` used; Nothing -> False }
    functions q e =
      [ Emitted (TopFun (nm k) (Just t) (map PVar ls) b) [] (emPos e) True | (k, t, ls, b) <- defs, need k, isInst "Applicative" ]
      where
        isInst c = maybe False (Map.member c) (Map.lookup q (prInstances proj))
        nm k = fromMaybe k (memberName proj q k)
        need k = wanted q k || (k == "map2" && any (wanted q) (["traverse", "sequence", "forEachA"] ++ [ "forEach" | not (isInst "Monad") ]))
        vars = maybe [] tiVars (Map.lookup q (prTypes proj))
        fixed = map mangle (take (length vars - 1) vars)
        (a, b', c) = case [ v | v <- [ [x] | x <- ['a' .. 'z'] ], v `notElem` fixed ] of { x : y : z : _ -> (TVar x, TVar y, TVar z); _ -> (TVar "a", TVar "b", TVar "c") }
        t x = TCon (Ref "" Nothing (typeName cx q)) (map TVar fixed ++ [x])
        list x = TCon (builtinRef "List" "List") [x]
        (-->) = TFun
        l i = Loc (negate (7000000000000 + i))
        self k = Var (Ref "" Nothing (nm k))
        loop k = Var (Ref "T5.Monad" (Just "T5.Monad") k)
        func = l 1 "func"; xs = l 2 "list"; x1 = l 3 "first"; x2 = l 4 "second"; state = l 5 "state"
        defs =
          [ ("map2", (a --> (b' --> c)) --> (t a --> (t b' --> t c)), [func, x1, x2]
            , Bin "|>" (Bin "|>" (App (self "ok") [Local func]) (App (self "andMap") [Local x1])) (App (self "andMap") [Local x2]))
          , ("traverse", (a --> t b') --> (list a --> t (list b')), [func, xs], App (loop "traverse") [self "ok", self "map2", Local func, Local xs])
          , ("sequence", list (t a) --> t (list a), [xs], App (loop "traverse") [self "ok", self "map2", builtin "Basics" "identity", Local xs])
          , ("forEachA", (a --> t b') --> (list a --> t (TTup [])), [func, xs], App (loop "forEachA") [self "ok", self "map2", Local func, Local xs])
          , if isInst "Monad"
              then ("forEach", (a --> t b') --> (list a --> t (TTup [])), [func, xs], App (loop "forEach") [self "ok", self "chain", Local func, Local xs])
              else ("forEach", (a --> t b') --> (list a --> t (TTup [])), [func, xs], App (loop "forEachA") [self "ok", self "map2", Local func, Local xs])
          , ("foldM", (b' --> (a --> t b')) --> (b' --> (list a --> t b')), [func, state, xs], App (loop "foldl") [self "ok", self "chain", Local func, Local state, Local xs])
          ]


-- PATTERN SYNONYMS: expanded where they are used


-- | Names in the synonym's definition are looked up in its module.
synContext :: Cx -> PatSyn -> Cx
synContext cx ps = cx { cxMod = psMod ps }


buildPatSyn :: Cx -> QName -> Ref -> PatSyn -> [Exp] -> Pos -> Tr Exp
buildPatSyn cx q _ ps args pos = do
  built <- case psBuild ps of
    Just mg -> do
      (qs, e) <- equations (synContext cx ps) Map.empty mg pos
      pure (if all isVar qs then Just ([ v | PVar v <- qs ], e) else Nothing)
    Nothing -> do
      (p, s, ds) <- pattern (synContext cx ps) (psPat ps)
      pure (if Map.null s && null ds then (,) [ locOf (synContext cx ps) v | v <- psVars ps ] <$> value p else Nothing)
  case built of
    Nothing -> hole Unmapped "-" ("pattern synonym as an expression: " ++ snd q) pos
    Just (vs, e) | length args >= length vs -> pure (app (substE (Map.fromList (zip (map locId vs) args)) e) (drop (length vs) args))
                 | otherwise -> do
                     missing <- mapM (const (fresh "v")) (drop (length args) vs)
                     pure (Lam (map PVar missing) (substE (Map.fromList (zip (map locId vs) (args ++ map Local missing))) e))
  where
    isVar = \case { PVar _ -> True; _ -> False }
    value = \case
      PVar v -> Just (Local v)
      PCon r ps' -> app (Var r) <$> mapM value ps'
      PTup ps' -> Tup <$> mapM value ps'
      PLst ps' -> Lst <$> mapM value ps'
      PNum n -> Just (Num n)
      PStr t -> Just (Str t)
      PChr c -> Just (Chr c)
      PView _ [(_, PNum n)] -> Just (Num n)
      PView _ [(Bin "==" (Local _) n, _)] -> Just n
      _ -> Nothing
