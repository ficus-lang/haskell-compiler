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


import Control.Monad (replicateM)
import Control.Monad.State.Strict (runState, get, gets, put, modify')
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Members as Members
import qualified AST.Selectors as Selectors
import qualified AST.Prim.Name as N
import qualified Data.Index as Index
import qualified Elm.ModuleName as ModuleName
import qualified Ficus.Mono.Sized as Sized
import qualified Ficus.ResolveTrace as ResolveTrace
import qualified AST.Prim.Module as Module
import qualified AST.Prim.TypeVar as TV
import qualified Reporting.Annotation as A
import qualified Type.Readout as R
import qualified Type.Recorder as Recorder

import Ficus.JsElab.Base (Result(..), Env(..), Unions, St(..), M, request, freshHidden, isVar, fresh, unresolved, refuse, counted, varExpr, basics, dummy, firstArg, fromChars)
import Ficus.JsElab.Types (bindPatterns, defNameOf, typeText, unionsOf, isVectorT, isVectorHome, sortKey, basicsMembers, isContainer, isCustomOrVar, nodeType, valueType, substT, sizedOf, superBindings, hasSuper, superOk, validFor, isBasics, builtinHead)
import Ficus.JsElab.Stamp (stampName, stamp, isRefusal, refusalText, allowed)
import Ficus.JsElab.When (needed)
import Ficus.JsElab.Facts (recordGlobal, recordUse, EqF(..))
import Ficus.JsElab.Let (bindDef, letInstance, usesOf, groupBySubst, renameDef, renameUses)
import Ficus.JsElab.Members (determined, eqFn, compareFn, dictMember, customMember, hiddenArg, memberAt)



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



-- HEADS


-- | what a use of a name becomes
data Head
  = Keep                                       -- ^ itself
  | Prefix Can.Expr [Can.Expr]                 -- ^ another function, called with these arguments first
  | Builder Int ([Can.Expr] -> Can.Expr)       -- ^ an expression of exactly this many arguments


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


applyHead :: A.Region -> Can.Expr -> Head -> [Can.Expr] -> M Can.Expr
applyHead region func h args =
  let at = A.At region in
  case h of
    Keep ->
      return (if null args then func else at (Can.Call func args))

    Prefix g hidden ->
      return (if null (hidden ++ args) then g else at (Can.Call g (hidden ++ args)))

    Builder n build
      | length args >= n ->
          let (now, rest) = splitAt n args in
          return (if null rest then build now else at (Can.Call (build now) rest))
      | otherwise ->
          do  names <- mapM (const fresh) [length args + 1 .. n]
              let params = map (\x -> at (Can.PVar x)) names
              return (at (Can.Lambda params (build (args ++ map (\x -> at (Can.VarLocal x)) names))))


-- | (JS-d3) an operator or a literal whose operand type has no member here: at a type variable (a `number` variable with
-- attached functions, whose other operators and literals JavaScript would compute with Elm's kernels) a refusal that names
-- the definition, else the `$customOperators` marker
unresolvedAt :: Env -> R.TType -> M ()
unresolvedAt env t =
  case R.strip t of
    R.TVar _ _ _ ->
      refuse (_where env ++ " (an operator or a literal at a type variable that has attached functions, such as `number has div`:"
              ++ " JavaScript needs every member of its type as a parameter, slice JS-e)")
    _ -> unresolved



-- CLASSIFY A USE


-- | a use of `home.name` whose scheme (its full type) is `scheme` (`constrained`: the written `$where` scheme, if the
-- name has one) at the recorded instance `inst`
classify :: Env -> A.Region -> ModuleName.Canonical -> N.Name -> R.TType -> Maybe Can.Type -> Maybe R.TType -> M Head
classify env region home name scheme written inst =
  case (written >>= Constraints.unwrap, inst) of
    -- (JS-d3, rule 5) a selector (A5b): the member of its subject's type at this use
    (_, _) | Selectors.isAttachedHome home ->
      case (written >>= Selectors.parts . Can.Forall Map.empty, inst) of
        (Just p, Just i) | Right s <- R.matchT (R.canToTType (Selectors._type p)) i, Just subject <- Map.lookup (Selectors._subject p) s ->
          do  m <- memberAt env (N.toChars (Selectors._member p)) subject
              case m of
                Just e -> counted >> return (Prefix e [])
                Nothing ->
                  do  request (N.toChars (Selectors._member p)) subject (Just i)
                      refuse ("the attached function `" ++ N.toChars name ++ "` by its bare name (its member is not known at the type here)")
                      return Keep
        _ ->
          do  refuse ("the attached function `" ++ N.toChars name ++ "` by its bare name (no recorded type)")
              return Keep

    -- (JS-c2) `Vector.sort` and `Vector.sortBy` of the overlay at an element (key) type Elm's `compare` does not order as C does
    (_, Just i) | isVectorHome env home, N.toChars name `elem` ["sort", "sortBy"], Just t <- sortKey i, not (validFor "compare" t) ->
      sortVia t

    -- (JS-d3, rule 5) an inferred scheme (A5a) is called as a written one: its definition got the hidden parameters
    -- (elabTop), or it keeps its marker and the program is refused

    (Just (real, required), Just i) ->
      do  let subst = fmap (determined env required) (either (const Nothing) Just (R.matchT (R.canToTType real) i))
          hidden <- mapM (hiddenArg env subst) required
          let display = Module.toChars (ModuleName._module home) ++ "." ++ Members.displayName name
          case sequence hidden of
            Just hs | Just s <- subst, all (uncurry superOk) (superBindings (R.canToTType real) s) ->
              do  counted
                  return (Prefix (A.At region (varExpr env region home name)) hs)
            Just _ | Just _ <- subst ->
              do  refuse (display ++ " (a `number`, `comparable` or `appendable` type variable of it at a custom type: JavaScript"
                          ++ " computes its operators and literals with Elm's kernels, slice JS-e)")
                  return Keep
            _ ->
              do  refuse (display ++ " (the attached functions it needs are not known at the types of this use: if the program"
                          ++ " compiles to C, please report it as a compiler bug)")
                  return Keep

    (Just _, Nothing) ->
      do  refuse (Module.toChars (ModuleName._module home) ++ "." ++ Members.displayName name ++ " (no recorded type)")
          return Keep

    -- (JS-d3, scope 5) `==` and `/=`: the member of a type with its own `eq`, a comparison of the containers that calls it
    (Nothing, _) | home == ModuleName.basics, N.toChars name `elem` ["eq", "neq"] ->
      eqHead env region (N.toChars name) inst

    (Nothing, _) | home == ModuleName.basics, Just member <- lookup (N.toChars name) basicsMembers ->
      case inst >>= firstArg of
        Just t | not (validFor member t) -> opHead env region (home, name) member t
        _ -> return Keep

    (Nothing, _) | hasSuper scheme ->
      case inst >>= \i -> either (const Nothing) Just (R.matchT scheme i) of
        Just s | all (uncurry superOk) (superBindings scheme s) -> return Keep
        -- (JS-d3, scope 2) `List.sort` and `List.sortBy` at a type with `compare` (or a list or tuple of one) are
        -- `List.sortWith` with the member
        Just s | home == ModuleName.list, N.toChars name `elem` ["sort", "sortBy"], (R.KComparable, t) : more <- superBindings scheme s
               , all (R.eqT t . snd) more ->
          sortVia t
        Just s | (_, t) : _ <- filter (not . uncurry superOk) (superBindings scheme s) -> superRefusal t
        _ -> unresolved >> return Keep

    _ -> return Keep
  where
    superRefusal t =
      do  refuse (Module.toChars (ModuleName._module home) ++ "." ++ Members.displayName name ++ " (a `number`, `comparable` or"
                  ++ " `appendable` type variable of it at " ++ typeText t ++ ": JavaScript computes it with Elm's kernels, slice JS-e)")
          return Keep

    -- `sort` and `sortBy` (of List, or of the overlay's Vector, JS-c2) at the element (or key) type `t`: `sortWith` with `compare` at t
    sortVia t =
      do  c <- compareFn env region t
          case c of
            Just cmp ->
              do  counted
                  a <- fresh
                  b <- fresh
                  let at = A.At region
                      sortWith = at (Can.VarForeign home (fromChars "sortWith") dummy)
                      var x = at (Can.VarLocal x)
                      by f = at (Can.Lambda [at (Can.PVar a), at (Can.PVar b)] (at (Can.Call cmp [at (Can.Call f [var a]), at (Can.Call f [var b])])))
                  return $
                    if N.toChars name == "sort"
                      then Prefix sortWith [cmp]
                      else Builder 2 (\xs -> case xs of { [f, l] -> at (Can.Call sortWith [by f, l]); _ -> at Can.Unit })
            Nothing -> superRefusal t


eqHead :: Env -> A.Region -> String -> Maybe R.TType -> M Head
eqHead env region op inst =
  case inst >>= firstArg of
    Nothing -> return Keep
    Just t ->
      do  r <- eqFn env region t
          case r of
            Structural -> return Keep
            EqFn f ->
              do  counted
                  let at = A.At region
                  if op == "eq"
                    then return (Prefix f [])
                    else return (Builder 2 (\xs -> at (Can.Call (at (basics "not")) [at (Can.Call f xs)])))
            Cannot why ->
              do  refuse (_where env ++ " (" ++ why ++ ", slice JS-e)")
                  return Keep


-- | rule 4: an operator or a `Basics` function whose operand type `t` is not one of Elm's: the member of `t`
opHead :: Env -> A.Region -> (ModuleName.Canonical, N.Name) -> String -> R.TType -> M Head
opHead env region _ member t =
  let
    -- the member at the operand type: a custom type's (rules 1 and 3) or, at a variable of the enclosing definition, its
    -- hidden parameter (JS-d3: `half x y = x / y` without a type annotation, A5a)
    memberHere m =
      case R.strip t of
        t' | m == "compare", isContainer t' || isVectorT env t' -> compareFn env region t'
        t'@(R.TCon th tn _) -> customMember env t' th tn m
        t'@(R.TVar _ _ _) -> dictMember env m t'
        _ -> return Nothing
  in
  case R.strip t of
    t0 | isCustomOrVar t0 || isContainer t0 ->
      case member of
        _ | member `elem` ["lt", "gt", "le", "ge"] ->
           do cmpM <- memberHere "compare"
              case cmpM of
                Just cmp ->
                  do  counted
                      let at = A.At region
                          (op, ctor, index) =
                            case member of
                              "lt" -> ("eq", "LT", Index.first)
                              "gt" -> ("eq", "GT", Index.third)
                              "le" -> ("neq", "GT", Index.third)
                              _    -> ("neq", "LT", Index.first)
                          order = at (Can.VarCtor Can.Enum ModuleName.basics (fromChars ctor) index dummy)
                          test = at (Can.VarForeign ModuleName.basics (fromChars op) dummy)
                      return (Builder 2 (\xs -> at (Can.Call test [at (Can.Call cmp xs), order])))
                Nothing -> unresolvedAt env t >> return Keep

          -- Elm's definitions (Basics.max, min, clamp) with the comparisons through the member `compare`
          | member `elem` ["max", "min", "clamp"] ->
           do cmpM <- memberHere "compare"
              case cmpM of
                Just cmp ->
                  do  counted
                      let arity = if member == "clamp" then 3 else 2
                      names <- replicateM arity fresh
                      let at = A.At region
                          var x = at (Can.VarLocal x)
                          order ctor index = at (Can.VarCtor Can.Enum ModuleName.basics (fromChars ctor) index dummy)
                          is a b ctor index = at (Can.Call (at (basics "eq")) [at (Can.Call cmp [a, b]), order ctor index])
                          body =
                            case (member, map var names) of
                              ("max", [x, y]) -> at (Can.If [(is x y "GT" Index.third, x)] y)
                              ("min", [x, y]) -> at (Can.If [(is x y "LT" Index.first, x)] y)
                              (_, [lo, hi, v]) -> at (Can.If [(is v lo "LT" Index.first, lo), (is v hi "GT" Index.third, hi)] v)
                              _ -> at Can.Unit
                          bind xs = foldr (\(n, x) b -> at (Can.Let (Can.Def (at n) [] x) b)) body (zip names xs)
                      return (Builder arity bind)
                Nothing -> unresolvedAt env t >> return Keep

          | otherwise ->
           do fM <- memberHere member
              case fM of
                Just f -> counted >> return (Prefix f [])
                Nothing -> unresolvedAt env t >> return Keep

    _ -> unresolvedAt env t >> return Keep


-- | an Int literal at a type that is not a `number` of Elm: at a sized type the value (checked as C checks it; a Float32
-- beyond 2^24 through `Float32.fromInt`, rounded as C rounds), at a custom type its `fromInt` (C: Spec.specExpr)
intLiteral :: Env -> A.Region -> Bool -> Int -> R.TType -> Can.Expr -> M Can.Expr
intLiteral env region negated n t original =
  let at = A.At region in
  case R.strip t of
    R.TCon th _ [] | Just Sized.U64 <- sizedOf t ->
      case Sized.literalValue Sized.U64 negated (toInteger n) of
        Right v -> counted >> return (word64Literal region th v)
        Left _ -> unresolved >> return original
    R.TCon th _ [] | Just s <- sizedOf t ->
      case Sized.literalValue s negated (toInteger n) of
        Right v
          | Sized.literalNeedsCall s v ->
              counted >> return (at (Can.Call (at (Can.VarForeign th (fromChars "fromInt") dummy)) [at (Can.Int (fromInteger v))]))
          | otherwise ->
              counted >> return (at (Can.Int (fromInteger v)))
        Left _ -> unresolved >> return original
    t'@(R.TCon th tn _) | not (builtinHead th tn), not negated ->
      do  f <- customMember env t' th tn "fromInt"
          case f of
            Just g -> counted >> return (at (Can.Call g [at (Can.Int n)]))
            Nothing -> unresolved >> return original
    _ -> unresolvedAt env t >> return original


-- | (JS-b) a `Word64` literal (a BigInt on JavaScript; `v` is C's int64 constant): `Word64.fromInt v` while a Number holds `v`
-- exactly, else built from its two 32 bit halves: `Word64.or (Word64.shiftLeftBy 32 (Word64.fromInt hi)) (Word64.fromInt lo)`
word64Literal :: A.Region -> ModuleName.Canonical -> Integer -> Can.Expr
word64Literal region home v =
  let
    at = A.At region
    var x = at (Can.VarForeign home (fromChars x) dummy)
    int k = at (Can.Int (fromInteger k))
    fromInt k = at (Can.Call (var "fromInt") [int k])
    u = v `mod` (2 ^ (64 :: Int))
    (hi, lo) = u `divMod` (2 ^ (32 :: Int))
  in
  if abs v <= 2 ^ (53 :: Int)
    then fromInt v
    else at (Can.Call (var "or") [at (Can.Call (var "shiftLeftBy") [int 32, fromInt hi]), fromInt lo])


-- | a Float literal at a type that is not Float: at Float32 `Float32.fromFloat` (the kernel C calls), at a custom type its
-- `fromFloat`
floatLiteral :: Env -> A.Region -> R.TType -> Can.Expr -> M Can.Expr
floatLiteral env region t original =
  let at = A.At region in
  case R.strip t of
    R.TCon th _ [] | Just s <- sizedOf t, Sized.isFloat s ->
      counted >> return (at (Can.Call (at (Can.VarForeign th (fromChars "fromFloat") dummy)) [original]))
    t'@(R.TCon th tn _) | not (builtinHead th tn) ->
      do  f <- customMember env t' th tn "fromFloat"
          case f of
            Just g -> counted >> return (at (Can.Call g [original]))
            Nothing -> unresolved >> return original
    _ -> unresolvedAt env t >> return original
