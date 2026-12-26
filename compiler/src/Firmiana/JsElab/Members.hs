{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Members
  ( determined
  , eqFn
  , compareFn
  , dictMember
  , customMember
  , hiddenArg
  , memberAt
  )
  where


-- Firmiana.JsElab: the choice of a member at a type, hidden arguments, equality and comparison.


import Control.Monad (replicateM)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified AST.BitOps as BitOps
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Members as Members
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Data.Index as Index
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Firmiana.JsEqCheck as EqCheck
import qualified Firmiana.ResolveTrace as ResolveTrace
import qualified AST.Prim.Module as Module
import qualified AST.Prim.TypeVar as TV
import qualified Reporting.Annotation as A
import qualified String as S
import qualified Type.Readout as R

import Firmiana.JsElab.Base (Env(..), St(..), M, request, fresh, varExpr, varMembers, basics, dummy, fromChars)
import Firmiana.JsElab.Types (isCoreType, hasMember, typeText, isVectorT, isContainer, substT, validFor, isBasics, builtinHead, noFunctions)
import Firmiana.JsElab.Facts (fact, softTrouble, recordSubst, EqF(..), eqTypeIn)



-- | (JS-d3, A5a rule 3) the variables of a scheme that only its requirements have (`get2 : a -> d` with `a has f : a -> c`,
-- `c has f : c -> d`): decided by the member of the subject's exact type (`W.f : W -> T` gives `c = T`), as the C
-- specializer decides them (Spec.determinedByMembers), until nothing changes
determined :: Env -> [Constraints.Required] -> R.Subst -> R.Subst
determined env required =
  go (length required + 1)
  where
    go :: Int -> R.Subst -> R.Subst
    go fuel s =
      let s' = foldl step s required in
      if fuel <= 0 || Map.size s' == Map.size s then s' else go (fuel - 1) s'

    step s (Constraints.Required m subject t) =
      case subject of
        Can.TVar v
          | Just (R.TCon th tn _) <- fmap R.strip (Map.lookup (TV.varToChars v) s)
          , not (builtinHead th tn)
          , Just mt <- memberTypeOf env th tn (N.toChars m)
          , Right s2 <- R.matchT (R.canToTType t) mt
          , all (\(k, x) -> maybe True (R.eqT x) (Map.lookup k s)) (Map.toList s2) ->
              Map.union s (Map.filter closed s2)
        _ -> s

    -- a type of the member's own variables would be taken for the scheme's: only closed types decide
    closed x =
      null (R.tvars x)


-- the type of the member `member` of a custom type (its real type when it has requirements)
memberTypeOf :: Env -> ModuleName.Canonical -> T.Name -> String -> Maybe R.TType
memberTypeOf env home tipe member =
  do  members <- Map.lookup (Members.typeId home tipe) (_table env)
      let mname = fromChars member
      written <- Map.lookup mname members
      Can.Forall _ t <-
        case written of
          Just ann -> Just ann
          Nothing | home == _home env -> Map.lookup (Members.mangle tipe mname) (_annotations env)
          Nothing -> Nothing
      return (R.canToTType (maybe t fst (Constraints.unwrap t)))


-- | how to compare two values of the type `t` as C does: Elm's `==` where no part of the type has its own `eq`, else a
-- function that calls the member at those parts (lists, tuples, records, Maybe, Array, Set and Dict values; a custom
-- type that holds a type with `eq` without one of its own is not done: C compares it field by field)
eqFn :: Env -> A.Region -> R.TType -> M EqF
eqFn env region t0 =
  go t0
  where
    at = A.At region
    var x = at (Can.VarLocal x)
    call f as = at (Can.Call f as)
    core home name = at (Can.VarForeign home (fromChars name) dummy)
    coreIn m name = core (ModuleName.Canonical Pkg.core (Module.fromString (S.fromChars m))) name
    andE a b = call (core ModuleName.basics "and") [a, b]
    eqE a b = call (core ModuleName.basics "eq") [a, b]
    use r a b = case r of { EqFn f -> call f [a, b]; _ -> eqE a b }
    lambda2 body =
      do  x <- fresh
          y <- fresh
          return (at (Can.Lambda [at (Can.PVar x), at (Can.PVar y)] (body (var x) (var y))))
    listEq r =
      lambda2 $ \x y ->
        andE (eqE (call (core ModuleName.list "length") [x]) (call (core ModuleName.list "length") [y]))
             (call (core ModuleName.list "all") [core ModuleName.basics "identity", call (core ModuleName.list "map2") [eqOf r, x, y]])
    eqOf r = case r of { EqFn f -> f; _ -> core ModuleName.basics "eq" }
    structural = all (\r -> case r of { Structural -> True; _ -> False })
    firstCannot rs = case [ why | Cannot why <- rs ] of { why : _ -> Just why; [] -> Nothing }

    go t =
      case R.strip t of
        t'@(R.TVar n k _) ->
          do  d <- dictMember env "eq" t'
              case d of
                Just e -> return (EqFn e)
                Nothing
                  | k /= R.KAny -> return Structural
                  | Just v <- Map.lookup n (_topVars env) -> fact (EqCheck.At (_encl env) (_encl env) v) >> return Structural
                  | Just lid <- Map.lookup n (_letVars env) -> fact (EqCheck.At (_encl env) lid n) >> softTrouble env n >> return Structural
                  | otherwise -> return Structural

        t'@(R.TCon h n args)
          -- (JS-c2) a Vector: its elements in order, as a List (C's vectorEq: the lengths, then the elements)
          | isVectorT env t', [e] <- args ->
              container e $ \r ->
                do  inner <- listEq r
                    lambda2 (\x y -> call inner [call (core h "toList") [x], call (core h "toList") [y]])
          | not (builtinHead h n), hasMember env h n "eq" ->
              do  m <- customMember env t' h n "eq"
                  return (maybe (Cannot ("`==` at " ++ typeText t' ++ ": its `eq` needs members not known here")) EqFn m)
          | h == ModuleName.list, [e] <- args -> container e listEq
          | isCoreType "Array" "Array" h n, [e] <- args -> container e (viaList "Array")
          | isCoreType "Set" "Set" h n, [e] <- args -> container e (viaList "Set")
          | isCoreType "Dict" "Dict" h n, [k, v] <- args -> container (R.TPair k v) (viaList "Dict")
          | h == ModuleName.maybe, [e] <- args ->
              container e $ \r -> lambda2 $ \x y ->
                call (core ModuleName.maybe "withDefault") [eqE x y, call (core ModuleName.maybe "map2") [eqOf r, x, y]]
          | otherwise ->
              do  rs <- mapM go args
                  case eqTypeIn env t' of
                    Just d -> return (Cannot ("`==` at " ++ typeText t' ++ ", which holds " ++ d ++ " (a type with its own `eq`) in a type without one"))
                    Nothing | structural rs -> return Structural
                            | otherwise -> return (Cannot ("`==` at " ++ typeText t' ++ ", whose type variables have `eq` members"))

        R.TPair a b ->
          do  rs <- mapM go [a, b]
              case (firstCannot rs, rs) of
                (Just why, _) -> return (Cannot why)
                (_, [ra, rb]) | not (structural rs) ->
                  EqFn <$> lambda2 (\x y ->
                    andE (use ra (call (core ModuleName.tuple "first") [x]) (call (core ModuleName.tuple "first") [y]))
                         (use rb (call (core ModuleName.tuple "second") [x]) (call (core ModuleName.tuple "second") [y])))
                _ -> return Structural

        R.TTriple a b c ->
          do  rs <- mapM go [a, b, c]
              case firstCannot rs of
                Just why -> return (Cannot why)
                Nothing | structural rs -> return Structural
                Nothing ->
                  do  xs <- replicateM 3 fresh
                      ys <- replicateM 3 fresh
                      let triple ns = case map (at . Can.PVar) ns of { [p, q, r] -> at (Can.PTriple p q r); _ -> at Can.PAnything }
                          tests = [ use r (var x) (var y) | (r, x, y) <- zip3 rs xs ys ]
                      return (EqFn (at (Can.Lambda [triple xs, triple ys] (foldr1 andE tests))))

        R.TRecord fields ext ->
          do  rs <- mapM go (Map.elems fields)
              case firstCannot rs of
                Just why -> return (Cannot why)
                Nothing | structural rs -> return Structural
                Nothing | Just _ <- ext -> return (Cannot ("`==` at an extensible record that holds a type with its own `eq`"))
                Nothing ->
                  EqFn <$> lambda2 (\x y ->
                    foldr1 andE [ use r (at (Can.Access x (at f))) (at (Can.Access y (at f))) | (f, r) <- zip (Map.keys fields) rs ])

        _ -> return Structural

    container e build =
      do  r <- go e
          case r of
            Structural -> return Structural
            Cannot why -> return (Cannot why)
            EqFn _ -> EqFn <$> build r

    viaList m r =
      do  inner <- listEq r
          lambda2 (\x y -> call inner [call (coreIn m "toList") [x], call (coreIn m "toList") [y]])


-- | (JS-d3, scope 2) `compare` at the type `t` as C orders it: the member of a custom type (or the parameter of the
-- enclosing definition), Elm's `compare` where it gives C's order, and lists (lexicographic, the shorter first) and tuples
-- (component by component) of those
compareFn :: Env -> A.Region -> R.TType -> M (Maybe Can.Expr)
compareFn env region t0 =
  fmap (fmap fromOrd) (go t0)
  where
    at = A.At region
    var x = at (Can.VarLocal x)
    call f as = at (Can.Call f as)
    core home name = at (Can.VarForeign home (fromChars name) dummy)
    builtin = core ModuleName.basics "compare"
    fromOrd r = case r of { Just f -> f; Nothing -> builtin }
    eqOrder o = call (core ModuleName.basics "eq") [o, at (Can.VarCtor Can.Enum ModuleName.basics (fromChars "EQ") Index.second dummy)]
    -- Nothing inside Just: Elm's `compare` gives C's order
    go :: R.TType -> M (Maybe (Maybe Can.Expr))
    go t =
      case R.strip t of
        t' | validFor "compare" t' -> return (Just Nothing)
        R.TCon h _ [e] | h == ModuleName.list ->
          do  r <- go e
              case r of
                Just (Just f) ->
                  do  x <- fresh
                      y <- fresh
                      o <- fresh
                      let notEq = at (Can.Lambda [at (Can.PVar o)] (call (core ModuleName.basics "not") [eqOrder (var o)]))
                          firstDiff = call (core ModuleName.list "head") [call (core ModuleName.list "filter") [notEq, call (core ModuleName.list "map2") [f, var x, var y]]]
                          byLength = call builtin [call (core ModuleName.list "length") [var x], call (core ModuleName.list "length") [var y]]
                      return (Just (Just (at (Can.Lambda [at (Can.PVar x), at (Can.PVar y)] (call (core ModuleName.maybe "withDefault") [byLength, firstDiff])))))
                Just Nothing -> return (Just Nothing)
                Nothing -> return Nothing
        R.TPair a b -> tuple [a, b]
        R.TTriple a b c -> tuple [a, b, c]
        -- (JS-c2) a Vector: as the List of its elements (C's vectorCmp: lexicographic, the shorter first); Elm's `compare` cannot
        -- take the handle, so this is always a function
        t'@(R.TCon th _ [e]) | isVectorT env t' ->
          do  r <- go (R.TCon ModuleName.list (T.nameFromString (S.fromChars "List")) [e])
              case r of
                Nothing -> return Nothing
                Just f ->
                  do  x <- fresh
                      y <- fresh
                      let toList v = call (core th "toList") [var v]
                      return (Just (Just (at (Can.Lambda [at (Can.PVar x), at (Can.PVar y)] (call (fromOrd f) [toList x, toList y])))))
        t'@(R.TCon th tn _) | not (builtinHead th tn) -> fmap (fmap Just) (customMember env t' th tn "compare")
        t'@(R.TVar _ _ _) -> fmap (fmap Just) (dictMember env "compare" t')
        _ -> return Nothing

    tuple parts =
      do  rs <- mapM go parts
          case sequence rs of
            Nothing -> return Nothing
            Just fs | all Maybe.isNothing fs -> return (Just Nothing)
            Just fs ->
              do  xs <- replicateM (length parts) fresh
                  ys <- replicateM (length parts) fresh
                  os <- replicateM (length parts) fresh
                  let pat ns = case map (at . Can.PVar) ns of
                                 [p, q] -> at (Can.PPair p q)
                                 [p, q, r] -> at (Can.PTriple p q r)
                                 _ -> at Can.PAnything
                      cmps = [ call (fromOrd f) [var x, var y] | (f, x, y) <- zip3 fs xs ys ]
                      -- let o1 = c1 in if o1 == EQ then (let o2 = c2 in ..) else o1
                      chain cs ns =
                        case (cs, ns) of
                          ([c], _) -> c
                          (c : rest, o : more) ->
                            at (Can.Let (Can.Def (at o) [] c) (at (Can.If [(eqOrder (var o), chain rest more)] (var o))))
                          _ -> at Can.Unit
                  return (Just (Just (at (Can.Lambda [pat xs, pat ys] (chain cmps os)))))


-- | (rule 2) the hidden parameter of the enclosing definition for `member` at the variable `t`, if it has one
dictMember :: Env -> String -> R.TType -> M (Maybe Can.Expr)
dictMember env member t =
  case t of
    R.TVar n _ rigid
      | Just local <- Map.lookup (n, member) (_dicts env) -> found local
      | rigid, Just local <- Map.lookup (takeWhile (/= '#') n, member) (_dicts env) -> found local
    _ -> return Nothing
  where
    found local =
      do  traceChoice member t "dict"
          return (Just (A.At A.zero (Can.VarLocal local)))


-- | the function that is the member `member` of the custom type `home.tipe`, with its constrained scheme when the member
-- has requirements of its own (rule 3); Nothing when the type does not have it, or has it with an inferred scheme (JS-d3)
memberOf :: Env -> ModuleName.Canonical -> T.Name -> String -> Maybe (Can.Expr_, Maybe Can.Type)
memberOf env home tipe member =
  do  members <- Map.lookup (Members.typeId home tipe) (_table env)
      let mname = fromChars member
      written <- Map.lookup mname members
      let global = Members.mangle tipe mname
      let scheme =
            case written of
              Just ann -> Just ann
              Nothing | home == _home env -> Map.lookup global (_annotations env)
              Nothing -> Nothing
      case scheme of
        Just (Can.Forall _ t) | Constraints.isWrapped t ->
          if Constraints.isInferred t then Nothing else Just (varExpr env A.zero home global, Just t)
        Nothing -> Nothing
        _ -> Just (varExpr env A.zero home global, Nothing)


-- | (rules 1 and 3) the member `member` of the custom type `home.tipe` at the exact type `t`: the member itself, or a member
-- with requirements applied to the members it requires at `t` (a constant one hoisted)
customMember :: Env -> R.TType -> ModuleName.Canonical -> T.Name -> String -> M (Maybe Can.Expr)
customMember env t home tipe member =
  do  -- (JS-d3, scope 5) the member is used at the instance its subject gives it (`Pair a`'s `eq` at `Pair Name`)
      case memberTypeOf env home tipe member of
        Just mt | Just s <- subjectSubst home tipe mt t ->
          recordSubst env (Members.homeChars home ++ "." ++ N.toChars (Members.mangle tipe (fromChars member))) mt s
        _ -> return ()
      customMember1 env t home tipe member


customMember1 :: Env -> R.TType -> ModuleName.Canonical -> T.Name -> String -> M (Maybe Can.Expr)
customMember1 env t home tipe member =
  case memberOf env home tipe member of
    Nothing -> return Nothing
    Just (f, Nothing) -> return (Just (A.At A.zero f))
    Just (f, Just wrapped) | Just (real, required) <- Constraints.unwrap wrapped ->
      case subjectSubst home tipe (R.canToTType real) t of
        Nothing -> return Nothing
        Just s ->
          do  args <- mapM (requiredAt env (Just s)) required
              case sequence args of
                Just as -> Just <$> closure env (A.At A.zero (Can.Call (A.At A.zero f) as))
                Nothing -> return Nothing
    Just _ -> return Nothing


-- the variables of a member's scheme, from the first occurrence of its own type in it (`Tree a` in `Tree a -> String`)
-- against the exact type
subjectSubst :: ModuleName.Canonical -> T.Name -> R.TType -> R.TType -> Maybe R.Subst
subjectSubst home tipe real t =
  case findCon real of
    Just c -> either (const Nothing) Just (R.matchT c t)
    Nothing -> Nothing
  where
    findCon x =
      case R.strip x of
        c@(R.TCon h n args) -> if h == home && n == tipe then Just c else firstJust (map findCon args)
        R.TFun a b -> firstJust [findCon a, findCon b]
        R.TPair a b -> firstJust [findCon a, findCon b]
        R.TTriple a b c -> firstJust [findCon a, findCon b, findCon c]
        R.TRecord fs e -> firstJust (map findCon (Map.elems fs) ++ maybe [] (\x' -> [findCon x']) e)
        _ -> Nothing
    firstJust = Maybe.listToMaybe . Maybe.catMaybes


-- | (rule 3) a closure that refers to no local is a constant: hoisted to a top level definition of the module, one per text
closure :: Env -> Can.Expr -> M Can.Expr
closure env e =
  case exprText e of
    Nothing -> return e
    Just key ->
      do  hs <- gets _hoisted
          name <-
            case Map.lookup key hs of
              Just (n, _) -> return n
              Nothing ->
                do  let n = fromChars ("jsd$hoist" ++ show (Map.size hs + 1))
                    modify' (\st -> st { _hoisted = Map.insert key (n, e) (_hoisted st) })
                    return n
          return (A.At A.zero (Can.VarTopLevel (_home env) name))


-- the text of an expression made only of top level names and calls of them (Nothing when it holds a local)
exprText :: Can.Expr -> Maybe String
exprText (A.At _ expr) =
  case expr of
    Can.VarTopLevel h n -> Just (Members.homeChars h ++ "." ++ N.toChars n)
    Can.VarForeign h n _ -> Just (Members.homeChars h ++ "." ++ N.toChars n)
    Can.Int n -> Just (show n)
    Can.Call f as -> do { ts <- mapM exprText (f : as); return ("(" ++ unwords ts ++ ")") }
    _ -> Nothing


-- | rule 1: the hidden argument for `a has m` at the type the use gives `a`
hiddenArg :: Env -> Maybe R.Subst -> Constraints.Required -> M (Maybe Can.Expr)
hiddenArg =
  requiredAt


-- the member a requirement `v has m` needs at the type the substitution gives `v`
requiredAt :: Env -> Maybe R.Subst -> Constraints.Required -> M (Maybe Can.Expr)
requiredAt env subst (Constraints.Required member subject memberType) =
  case (subst, subject) of
    (Just s, Can.TVar v) | Just t <- Map.lookup (TV.varToChars v) s ->
      do  r <- memberAt env (N.toChars member) t
          case r of
            Nothing -> request (N.toChars member) t (Just (substT s (R.canToTType memberType)))
            Just _ -> return ()
          return r
    _ -> return Nothing


-- | the member `member` at the exact type `t`: at a type variable of the enclosing constrained definition its hidden
-- parameter (rule 2), the written member of a custom type (with the members it requires, rule 3), the definition of
-- elm/core that is the member of a built-in type (AST.WellKnown.builtinHas); Nothing otherwise
memberAt :: Env -> String -> R.TType -> M (Maybe Can.Expr)
memberAt env member t =
  case R.strip t of
    -- (JS-d3) a variable of an inferred definition, by its unique name
    R.TVar n _ _ | Just local <- Map.lookup (n, member) (_dicts env) ->
      do  traceChoice member (R.strip t) "dict"
          return (Just (A.At A.zero (Can.VarLocal local)))
    R.TVar n _ True | Just local <- Map.lookup (takeWhile (/= '#') n, member) (_dicts env) ->
      do  traceChoice member (R.strip t) "dict"
          return (Just (A.At A.zero (Can.VarLocal local)))
    -- (JS-c2) `compare` and `eq` on a Vector through its elements
    t' | isVectorT env t', member == "compare" ->
      do  r <- compareFn env A.zero t'
          mapM_ (const (traceChoice member t' "builtin")) r
          return r
    t' | isVectorT env t', member == "eq" ->
      do  r <- eqFn env A.zero t'
          case r of
            Structural -> traceChoice member t' "builtin" >> return (Just (A.At A.zero (basics "eq")))
            EqFn f -> traceChoice member t' "builtin" >> return (Just f)
            Cannot _ -> return Nothing
    t'@(R.TCon th tn _) | not (builtinHead th tn) ->
      do  r <- customMember env t' th tn member
          case r of
            Just f -> traceChoice member t' "member" >> return (Just f)
            -- the structural `==` of a custom type without an `eq` member (a module that defines one is refused)
            Nothing | member == "eq" && Map.notMember (fromChars "eq") (Map.findWithDefault Map.empty (Members.typeId th tn) (_table env)) ->
              traceChoice member t' "builtin" >> return (Just (A.At A.zero (basics "eq")))
            Nothing -> return Nothing
    t' ->
      case builtinMember member t' of
        Just e -> traceChoice member t' "builtin" >> return (Just (A.At A.zero e))
        -- (JS-d3, scope 2) `compare` on a list or a tuple through the members of its parts
        Nothing | member == "compare", isContainer t' ->
          do  r <- compareFn env A.zero t'
              mapM_ (const (traceChoice member t' "builtin")) r
              return r
        -- (JS-d3, scope 5) `eq` on a type that holds one with its own `eq`
        Nothing | member == "eq" ->
          do  r <- eqFn env A.zero t'
              case r of
                Structural -> traceChoice member t' "builtin" >> return (Just (A.At A.zero (basics "eq")))
                EqFn f -> traceChoice member t' "builtin" >> return (Just f)
                Cannot _ -> return Nothing
        Nothing -> return Nothing


-- (risk 1) a line of the trace (Firmiana.ResolveTrace), only when it is on
traceChoice :: String -> R.TType -> String -> M ()
traceChoice member t choice =
  if not ResolveTrace.enabled then return () else
  modify' (\st -> st { _trace = ("js\t" ++ member ++ "\t" ++ headText t ++ "\t" ++ choice) : _trace st })
  where
    headText x =
      case x of
        R.TCon h n _ -> Members.typeId h n
        R.TPair _ _ -> "(tuple)"
        R.TTriple _ _ _ -> "(tuple)"
        R.TRecord _ _ -> "(record)"
        R.TUnit -> "(unit)"
        R.TFun _ _ -> "(fun)"
        _ -> "(var)"


builtinMember :: String -> R.TType -> Maybe Can.Expr_
builtinMember member t
  -- a `number`, `comparable` or `appendable` variable not decided here (a literal: C defaults it to Int): Elm's kernels
  -- work at every type the variable can take
  | R.TVar _ kind _ <- t, Just ok <- lookup kind varMembers =
      if member `elem` ok then builtinMember member (R.TCon ModuleName.basics (T.nameFromString (S.fromChars (if kind `elem` [R.KAppendable, R.KCompAppend] then "String" else "Int"))) []) else Nothing
  | isBasics "Int" t || isBasics "Float" t =
      let float = isBasics "Float" t in
      case member of
        "add" -> Just (basics "add")
        "sub" -> Just (basics "sub")
        "mul" -> Just (basics "mul")
        "pow" -> Just (basics "pow")
        "neg" -> Just (basics "negate")
        "abs" -> Just (basics "abs")
        "compare" -> Just (basics "compare")
        "eq" -> Just (basics "eq")
        "zero" -> Just (Can.Int 0)
        "fromInt" -> Just (basics (if float then "toFloat" else "identity"))
        "div" | float -> Just (basics "fdiv")
        "fromFloat" | float -> Just (basics "identity")
        "idiv" | not float -> Just (basics "idiv")
        "mod" | not float -> Just (basics "modBy")
        "rem" | not float -> Just (basics "remainderBy")
        -- (BITOPS) the functions of the bitwise operators: the overlay's, on the 64 bit pattern (FmnOverlayBits)
        _ | not float, Just f <- BitOps.intFunction member -> Just (Can.VarForeign BitOps.intHome (fromChars f) dummy)
        _ -> Nothing
  | member == "compare" && validFor "compare" t = Just (basics "compare")
  | member == "append" && validFor "append" t = Just (basics "append")
  | member == "eq" && noFunctions t = Just (basics "eq")
  | otherwise = Nothing
