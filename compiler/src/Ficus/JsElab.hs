{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- | JS-d1 (docs/JS-FEATURES-DESIGN.md sections 2, 4 and 8): elaboration for the JavaScript output.
--
-- The C specializer picks a member by the exact type of each use.  The JavaScript generator has no types, so for a
-- module that the JavaScript output would refuse today (a node of `Nitpick.Constraints.constrainedNodes`, or a use of a
-- constrained function of another module) the same choice is written into the canonical module before `Optimize`:
--
--   * rule 1: a constrained function used at a known type head `T` gets its hidden arguments, `T$$m` for a custom
--     (or sized) type, the definition of elm/core for a built-in type (`sum [ Money 1 ]` is `sum Money$$zero Money$$add [..]`);
--   * rule 4: an operator or `Basics` function at a type with members is the member: `a + b` at `Word8` is
--     `Word8$$add a b` (the JavaScript kernel, Ficus.JsOverlay), `a < b` at `Money` is `Money$$compare a b == LT`
--     (the definitions `ficLt` .. `ficGe` of the C overlay).
--
-- JS-d2 adds (section 2, rules 2 and 3; section 8, risks 1 and 2):
--
--   * rule 2: inside a constrained definition, a use at one of its own type variables passes the definition's hidden
--     parameter (`a$has$m as local`: the local), through any number of nested constrained calls;
--   * rule 3: a member with requirements of its own (`show : Tree a -> String where a has show`) is passed as the member
--     applied to the members it requires (`Tree$$show Money$$show`); a closure with no local in it is a constant, hoisted to a
--     top level definition `jsd$hoistN` of the module (made once);
--   * `max`, `min` and `clamp` at a type with `compare` are Elm's definitions with the member (`if compare x y == GT ...`);
--     an Int literal at a custom type is its `fromInt`, at a sized type the value (Float32 beyond 2^24: `Float32.fromInt`),
--     a Float literal at Float32 `Float32.fromFloat`, at a custom type its `fromFloat`, as the C specializer makes them;
--   * risk 2: a let definition generalized over `number`/`comparable`/`appendable` whose uses all give it the same instance
--     is elaborated at that instance (a use at a variable of the enclosing definition gets that definition's parameter);
--     uses at different instances stay refused;
--   * risk 1: `memberAt` and the C specializer's `memberRef` write their choices to the trace of Ficus.ResolveTrace.
--
-- JS-d3 adds (section 2, rule 5; scope items of the slice):
--
--   * rule 5: a selector (a bare attached function name, A5b) is the member of its subject's type at the use; a top level
--     definition whose requirements were inferred (A5a) gets hidden parameters on JavaScript in the order of its scheme
--     (elabTop), so its uses pass them as for a written `where`; a scheme variable only a requirement has is decided by
--     the member of the subject's type (`determined`, as Spec.determinedByMembers);
--   * scope 4: a let definition whose generic elaboration leaves a use unresolved is copied once per instance (letCopies);
--   * scope 2: `compare` (and `<` .. `>=`, `max` ..) on lists and tuples of types with `compare` (compareFn), `List.sort`
--     and `List.sortBy` as `List.sortWith` with the member;
--   * scope 5: `==` and `/=` at a type with its own `eq` are the member, inside lists, tuples, records, Maybe, Array, Set
--     and Dict values a comparison that calls it (eqFn); `==` at a type variable is a fact for the whole-program check of
--     Ficus.JsEqCheck (Generate), as are the uses that give a function's variable a type with `eq`;
--   * packages are elaborated too (Details), and `allowed` reads the package graph.
--
-- What stays refused: a `number`/`comparable`/`appendable` variable at a custom type (Elm's kernels, `Dict` keys), a custom
-- type without `eq` that holds one with it, a type with `eq` reaching a polymorphic `==` (slice JS-e): a refusal marker
-- `$jsRefuse$text` that says why, or the `$customOperators` marker.
-- The canonical module of the build (interface, docs, the C output) is not changed; only the objects are.
--
-- A module that went through here carries the stamp node `$jsElab2` (JS-d3: `$jsElab1` before inferred definitions took
-- hidden parameters).  `allowed` lets the JavaScript output call a constrained definition only when its module and every
-- module that refers to it have the stamp, so an object file written by an older compiler (no stamp, or the old one:
-- calls without the hidden arguments) is refused, never run (risk 6).
module Ficus.JsElab
  ( needed
  , Result(..)
  , elaborate
  , stamp
  , isRefusal
  , refusalText
  , allowed
  , unionsOf
  , stampName
  )
  where


import Control.Monad.State.Strict (runState, get, gets, put, modify')
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Members as Members
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified Ficus.ResolveTrace as ResolveTrace
import qualified AST.Prim.Module as Module
import qualified AST.Prim.TypeVar as TV
import qualified Reporting.Annotation as A
import qualified Type.Readout as R
import qualified Type.Recorder as Recorder

import Ficus.JsElab.Base (Result(..), Env(..), Unions, St(..), M, freshHidden, isVar, fromChars)
import Ficus.JsElab.Types (bindPatterns, defNameOf, unionsOf, nodeType, valueType, substT, sizedOf, validFor, isBasics)
import Ficus.JsElab.Stamp (stampName, stamp, isRefusal, refusalText, allowed)
import Ficus.JsElab.When (needed)
import Ficus.JsElab.Facts (recordGlobal, recordUse)
import Ficus.JsElab.Let (bindDef, letInstance, usesOf, groupBySubst, renameDef, renameUses)
import Ficus.JsElab.Literals (intLiteral, floatLiteral)
import Ficus.JsElab.Operators (Head(..), applyHead, classify, opHead)



-- | the member table of the module (Type.Members.toTable), the annotations of its top level definitions (constrained
-- ones as `$where` schemes), the recorded types
elaborate :: Map.Map String (Map.Map N.Name (Maybe Can.Annotation)) -> Unions -> Map.Map N.Name Can.Annotation -> R.Typed -> Can.Module -> Result
elaborate table unions annotations typed modul@(Can.Module home _ _ decls _ _ _ _) =
  let
    env = Env home table annotations typed Map.empty Map.empty Map.empty "" unions Map.empty Map.empty Map.empty ""
    (decls', st) = runState (elabDecls env decls) (St 0 0 False [] Map.empty [] 0 [] [] [])
    -- (rule 3) the hoisted closures, as top level values in front of the definitions (the object graph orders them)
    hoisted = List.sortOn fst [ (n, e) | (n, e) <- Map.elems (_hoisted st) ]
    decls'' = foldr (\(n, e) rest -> Can.Declare (Can.Def (A.At A.zero n) [] e) rest) decls' hoisted
  in
  ResolveTrace.emit (reverse (_trace st)) `seq`
  Result (modul { Can._decls = decls'' }) (_uses st) (_bad st) (List.nub (reverse (_refused st))) (_inferredDone st)
    (Set.toList (Set.fromList (_eqFacts st)))


elabDecls :: Env -> Can.Decls -> M Can.Decls
elabDecls env decls =
  case decls of
    Can.Declare d rest -> Can.Declare <$> elabTop env d <*> elabDecls env rest
    Can.DeclareRec d ds rest -> Can.DeclareRec <$> elabTop env d <*> mapM (elabTop env) ds <*> elabDecls env rest
    Can.SaveTheEnvironment -> return Can.SaveTheEnvironment


elabDef :: Env -> Can.Def -> M Can.Def
elabDef env0 def =
  let
    -- (rule 2) a constrained definition: its hidden parameters stand for the members at its own type variables
    env = env0 { _dicts = Map.union (Map.fromList [ ((v, N.toChars m), l) | Constraints.Hidden v m l <- Constraints.hiddenOfDef def ]) (_dicts env0) }
  in
  case def of
    Can.Def name args body ->
      Can.Def name args <$> elabExpr (bindPatterns args env) body
    Can.TypedDef name free args body tipe ->
      Can.TypedDef name free args <$> elabExpr (bindPatterns (map fst args) env) body <*> pure tipe


-- | (JS-d3, rule 5) a top level definition without a type annotation whose requirements the solver inferred (A5a; its
-- scheme is `$where real $inferred ($has$m a t) ..`) gets hidden parameters on JavaScript, in the order of its scheme, as a
-- written `where` has them (`total (a$has$add as jsd$h1) (a$has$zero as jsd$h2) xs`): every use passes them (rules 1 and
-- 2), and the uses in its body at its own variables (the recorded unique names) are the parameters (rule 2).  When a
-- requirement is not at a variable of the recorded type, the definition stays as it is and keeps its refusal marker.
elabTop :: Env -> Can.Def -> M Can.Def
elabTop env0 def =
  let
    A.At region name = defNameOf def
    -- the variables of its scheme by their unique names (the recorded type against the annotation)
    topVars =
      Maybe.fromMaybe Map.empty $
        do  Can.Forall _ t <- Map.lookup name (_annotations env0)
            recorded <- Map.lookup (Recorder.defKey region name) (R._defs (_typed env0))
            s <- either (const Nothing) Just (R.matchT (R.canToTType (maybe t fst (Constraints.unwrap t))) recorded)
            return (Map.fromList [ (n, v) | (v, x) <- Map.toList s, R.TVar n _ _ <- [R.strip x] ])
  in
  elabTop1 (env0 { _where = Module.toChars (ModuleName._module (_home env0)) ++ "." ++ Members.displayName name
                 , _encl = Members.homeChars (_home env0) ++ "." ++ N.toChars name
                 , _topVars = topVars }) def


elabTop1 :: Env -> Can.Def -> M Can.Def
elabTop1 env def =
  case def of
    Can.Def (A.At region name) args body
      | Just (Can.Forall _ t) <- Map.lookup name (_annotations env)
      , Constraints.isInferred t
      , Just (real, required) <- Constraints.unwrap t
      , Just recorded <- Map.lookup (Recorder.defKey region name) (R._defs (_typed env))
      , Right s0 <- R.matchT (R.canToTType real) recorded ->
          do  -- a requirement at a variable that is not in the real type (`get2 w = get (get w)`: `c has f` for the
              -- result of the inner call): the members the body asks for at variables, followed from the known ones
              st0 <- get
              _ <- elabExpr (bindPatterns args env) body
              requests <- gets _requests
              put st0
              let s = follow requests required s0
              case mapM (uniqueOf s) required of
                Just keys -> withHidden keys
                Nothing -> elabDef env def
    _ ->
      elabDef env def
  where
    withHidden keys =
      case def of
        Can.Def located@(A.At _ name) args body ->
          do  locals <- mapM (const freshHidden) keys
              let hidden = [ A.At A.zero (Can.PAlias (A.At A.zero (Can.PVar (Constraints.marker v m))) l) | ((v, m, _), l) <- zip keys locals ]
                  dicts = Map.fromList [ ((n, N.toChars m), l) | ((_, m, n), l) <- zip keys locals ]
                  env' = env { _dicts = Map.union dicts (_dicts env) }
              modify' (\st -> st { _inferredDone = name : _inferredDone st })
              Can.Def located (hidden ++ args) <$> elabExpr (bindPatterns args env') body
        _ -> elabDef env def

    uniqueOf s (Constraints.Required m subject _) =
      case subject of
        Can.TVar v | Just (R.TVar n _ _) <- fmap R.strip (Map.lookup (TV.varToChars v) s) -> Just (TV.varToChars v, m, n)
        _ -> Nothing


-- | (JS-d3) the variables of requirements that the real type does not have: a requirement `v has m : t` whose `v` is known
-- (the unique variable `n`) and a request of the body for `m` at `n` with the member type `ti` give the variables of `t`
-- (matched against `ti`), until nothing changes
follow :: [(String, String, Maybe R.TType)] -> [Constraints.Required] -> R.Subst -> R.Subst
follow requests required =
  go (length required + 1)
  where
    go :: Int -> R.Subst -> R.Subst
    go fuel s =
      let s' = foldl step s required in
      if fuel <= 0 || Map.size s' == Map.size s then s' else go (fuel - 1) s'

    step s (Constraints.Required m subject t) =
      case subject of
        Can.TVar v | Just (R.TVar n _ _) <- fmap R.strip (Map.lookup (TV.varToChars v) s) ->
          case [ ti | (n', m', Just ti) <- requests, n' == n, m' == N.toChars m ] of
            ti : _ | Right s2 <- R.matchT (R.canToTType t) ti -> Map.union s s2
            _ -> s
        _ -> s


elabExpr :: Env -> Can.Expr -> M Can.Expr
elabExpr env located@(A.At region expr) =
  let at = A.At region in
  case expr of
    Can.Call func args ->
      do  args' <- mapM (elabExpr env) args
          (func', h) <- headOf env func
          applyHead region func' h args'

    Can.Binop op home name (Can.Forall fv scheme) l r ->
      do  l' <- elabExpr env l
          r' <- elabExpr env r
          let inst = R.TFun <$> valueType env l <*> (R.TFun <$> valueType env r <*> nodeType env located)
          recordGlobal env home name scheme inst
          h <- classify env region home name (R.canToTType scheme) Nothing inst
          case h of
            Keep -> return (at (Can.Binop op home name (Can.Forall fv scheme) l' r'))
            _ -> applyHead region (at (Can.VarForeign home name (Can.Forall fv scheme))) h [l', r']

    -- a literal at a sized type (`-128` at Int8): the value, as C makes it (`128` alone does not fit)
    Can.Negate (A.At _ (Can.Int n)) | Just t <- nodeType env located, Just _ <- sizedOf t ->
      intLiteral env region True n t located

    Can.Negate e ->
      do  e' <- elabExpr env e
          case nodeType env located of
            Just t | not (validFor "neg" t) ->
              do  h <- opHead env region (ModuleName.basics, N.negate) "neg" t
                  case h of
                    Keep -> return (at (Can.Negate e'))
                    _ -> applyHead region (at (Can.Negate e')) h [e']
            _ -> return (at (Can.Negate e'))

    Can.Int n ->
      case nodeType env located of
        Just t | not (validFor "add" t) -> intLiteral env region False n t located
        _ -> return located

    Can.Float _ ->
      case fmap R.strip (nodeType env located) of
        Just t | not (isBasics "Float" t) -> floatLiteral env region t located
        _ -> return located

    _ | isVar expr ->
      do  (func', h) <- headOf env located
          applyHead region func' h []

    Can.List es -> at . Can.List <$> mapM (elabExpr env) es
    Can.Lambda ps e -> at . Can.Lambda ps <$> elabExpr (bindPatterns ps env) e
    Can.If bs e -> at <$> (Can.If <$> mapM (\(c, x) -> (,) <$> elabExpr env c <*> elabExpr env x) bs <*> elabExpr env e)
    Can.Let d e ->
      case letInstance env d e of
        Just s ->
          do  let A.At _ name = defNameOf d
              d' <- elabLocalDef env { _subst = Map.union s (_subst env) } d
              at . Can.Let d' <$> elabExpr env { _locals = Map.insert name Nothing (_locals env) } e
        Nothing ->
          do  st0 <- get
              let env' = bindDef env d
              d' <- elabLocalDef env d
              generic <- at . Can.Let d' <$> elabExpr env' e
              st1 <- get
              if _troubles st1 == _troubles st0 then return generic else
                -- (JS-d3, scope 4) a let definition that is polymorphic in a way JavaScript cannot dispatch: one copy per
                -- instance its uses give it (a use at a variable of the enclosing definition: that definition's parameter)
                do  put st0
                    copies <- letCopies env region d e
                    st2 <- get
                    case copies of
                      Just r | _troubles st2 == _troubles st0 -> return r
                      _ -> put st1 >> return generic
    Can.LetRec ds e ->
      do  let env' = foldl bindDef env ds
          ds' <- mapM (elabLocalDef env') ds
          at . Can.LetRec ds' <$> elabExpr env' e
    Can.LetDestruct p x e ->
      at <$> (Can.LetDestruct p <$> elabExpr env x <*> elabExpr (bindPatterns [p] env) e)
    Can.Case e bs ->
      at <$> (Can.Case <$> elabExpr env e <*> mapM (\(Can.CaseBranch p b) -> Can.CaseBranch p <$> elabExpr (bindPatterns [p] env) b) bs)
    Can.Access e f -> at . flip Can.Access f <$> elabExpr env e
    Can.Update n e fs ->
      at <$> (Can.Update n <$> elabExpr env e <*> traverse (\(Can.FieldUpdate r x) -> Can.FieldUpdate r <$> elabExpr env x) fs)
    Can.Record fs -> at . Can.Record <$> traverse (elabExpr env) fs
    Can.Pair a b -> at <$> (Can.Pair <$> elabExpr env a <*> elabExpr env b)
    Can.Triple a b c -> at <$> (Can.Triple <$> elabExpr env a <*> elabExpr env b <*> elabExpr env c)
    _ -> return located


-- | (JS-d3) a let definition elaborated once per instance of its uses: `let f = .. in .. f (Money 1) .. f (Vec 1 2)` is
-- `let f$jsd1 = ..(at Money).. in let f$jsd2 = ..(at Vec).. in .. f$jsd1 (Money 1) .. f$jsd2 (Vec 1 2)`.  Nothing when a
-- use has no recorded type.
letCopies :: Env -> A.Region -> Can.Def -> Can.Expr -> M (Maybe Can.Expr)
letCopies env region def body =
  let
    A.At nameRegion name = defNameOf def
    schemeM = fmap (substT (_subst env)) (Map.lookup (Recorder.defKey nameRegion name) (R._defs (_typed env)))
  in
  case schemeM of
    Nothing -> return Nothing
    Just scheme ->
      let
        vars = map fst (R.tvars scheme)
        uses = usesOf name body
        instOf u = nodeType env u >>= \i -> either (const Nothing) Just (R.matchT scheme i)
      in
      case mapM instOf uses of
        Nothing -> return Nothing
        Just substs0 ->
          do  let substs = map (Map.filterWithKey (\v _ -> v `elem` vars)) substs0
                  groups = groupBySubst vars (zip [ r | A.At r _ <- uses ] substs)
                  named = zip [ (1 :: Int) .. ] groups
                  newName k = if length groups == 1 then name else fromChars (N.toChars name ++ "$jsd" ++ show k)
                  renames = Map.fromList [ (r, newName k) | (k, (_, rs)) <- named, r <- rs ]
              copies <- mapM (\(k, (s, _)) -> elabLocalDef env { _subst = Map.union s (_subst env) } (renameDef (newName k) def)) named
              let locals = foldr (\(k, _) -> Map.insert (newName k) Nothing) (Map.insert name Nothing (_locals env)) named
              body' <- elabExpr env { _locals = locals } body
              let body'' = renameUses name renames body'
              return (Just (foldr (\d b -> A.At region (Can.Let d b)) body'' copies))


-- the body of a let definition sees its own arguments as monomorphic names
elabLocalDef :: Env -> Can.Def -> M Can.Def
elabLocalDef env def =
  elabDef env def


headOf :: Env -> Can.Expr -> M (Can.Expr, Head)
headOf env located@(A.At region expr) =
  case expr of
    Can.VarLocal name ->
      case Map.lookup name (_locals env) of
        Just (Just scheme) ->
          do  mapM_ (\lid -> recordUse env lid scheme (nodeType env located)) (Map.lookup name (_letIds env))
              h <- classify env region (_home env) name scheme Nothing (nodeType env located)
              return (located, h)
        _ -> return (located, Keep)

    Can.VarTopLevel home name ->
      case Map.lookup name (_annotations env) of
        Just (Can.Forall _ t) ->
          do  recordGlobal env home name t (nodeType env located)
              h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
              return (located, h)
        Nothing -> return (located, Keep)

    Can.VarForeign home name (Can.Forall _ t) ->
      do  recordGlobal env home name t (nodeType env located)
          h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
          return (located, h)

    Can.VarOperator _ home name (Can.Forall _ t) ->
      do  recordGlobal env home name t (nodeType env located)
          h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
          return (located, h)

    _ ->
      do  e <- elabExpr env located
          return (e, Keep)
