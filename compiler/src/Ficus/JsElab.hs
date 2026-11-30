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
import Control.Monad.State.Strict (State, runState, get, gets, put, modify')
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set

import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Members as Members
import qualified AST.Optimized as Opt
import qualified AST.Selectors as Selectors
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Data.Index as Index
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Ficus.JsEqCheck as EqCheck
import qualified Ficus.JsVecElab as JsVecElab
import qualified Ficus.Mono.Sized as Sized
import qualified Ficus.ResolveTrace as ResolveTrace
import qualified AST.Prim.Module as Module
import qualified AST.Prim.TypeVar as TV
import qualified Reporting.Annotation as A
import qualified String as S
import qualified Type.Readout as R
import qualified Type.Recorder as Recorder



-- WHEN


-- | does the JavaScript output need the elaboration of this module?  Only when it would refuse the module today (one of
-- its nodes is refused) or when the module calls a constrained function (its scheme is a `$where` scheme).  An Elm
-- module has neither, so its objects are the ones `Compile.compile` makes (risk 4).
needed :: [Opt.Global] -> Map.Map String (Map.Map N.Name (Maybe Can.Annotation)) -> Can.Module -> Bool
needed refused table (Can.Module _ _ _ decls _ _ _ _) =
  -- (JS-d3, scope 5) a module that sees a type with its own `eq` writes the facts of Ficus.JsEqCheck
  not (null refused) || any defUses (defsOf decls) || any (Map.member (fromChars "eq")) (Map.elems table)
  where
    defUses def =
      case def of
        Can.Def _ _ body -> usesWrapped body
        Can.TypedDef _ _ _ body _ -> usesWrapped body


usesWrapped :: Can.Expr -> Bool
usesWrapped (A.At _ expr) =
  case expr of
    Can.VarForeign _ _ (Can.Forall _ t) -> Constraints.isWrapped t
    Can.VarOperator _ _ _ (Can.Forall _ t) -> Constraints.isWrapped t
    Can.Binop _ _ _ (Can.Forall _ t) l r -> Constraints.isWrapped t || usesWrapped l || usesWrapped r
    _ -> any usesWrapped (children expr)


children :: Can.Expr_ -> [Can.Expr]
children expr =
  case expr of
    Can.List es -> es
    Can.Negate e -> [e]
    Can.Binop _ _ _ _ l r -> [l, r]
    Can.Lambda _ e -> [e]
    Can.Call f as -> f : as
    Can.If bs e -> concatMap (\(c, x) -> [c, x]) bs ++ [e]
    Can.Let d e -> defBody d : [e]
    Can.LetRec ds e -> map defBody ds ++ [e]
    Can.LetDestruct _ x e -> [x, e]
    Can.Case e bs -> e : [ b | Can.CaseBranch _ b <- bs ]
    Can.Access e _ -> [e]
    Can.Update _ e fs -> e : [ x | Can.FieldUpdate _ x <- Map.elems fs ]
    Can.Record fs -> Map.elems fs
    Can.Pair a b -> [a, b]
    Can.Triple a b c -> [a, b, c]
    _ -> []


defBody :: Can.Def -> Can.Expr
defBody def =
  case def of
    Can.Def _ _ body -> body
    Can.TypedDef _ _ _ body _ -> body


defsOf :: Can.Decls -> [Can.Def]
defsOf decls =
  case decls of
    Can.Declare d rest -> d : defsOf rest
    Can.DeclareRec d ds rest -> d : ds ++ defsOf rest
    Can.SaveTheEnvironment -> []



-- ELABORATE


data Result =
  Result
    { _module :: Can.Module      -- ^ the module to optimize for JavaScript
    , _customUses :: Int         -- ^ uses at a custom type that were elaborated
    , _unresolved :: Bool        -- ^ a use at a custom type that was not (the `$customOperators` marker stays)
    , _refusals :: [String]      -- ^ constrained calls that were not elaborated
    , _inferred :: [N.Name]      -- ^ (JS-d3, rule 5) the inferred constrained top level definitions given hidden parameters
    , _facts :: [EqCheck.Fact]   -- ^ (JS-d3, scope 5) the facts of the `eq` check
    }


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


data Env =
  Env
    { _home :: ModuleName.Canonical
    , _table :: Map.Map String (Map.Map N.Name (Maybe Can.Annotation))
    , _annotations :: Map.Map N.Name Can.Annotation
    , _typed :: R.Typed
    , _locals :: Map.Map N.Name (Maybe R.TType)    -- ^ the scheme of a let definition (Nothing: a monomorphic name)
    , _dicts :: Map.Map (String, String) N.Name    -- ^ (rule 2) the hidden parameters of the enclosing definition, by type variable and member
    , _subst :: R.Subst                            -- ^ (risk 2) the instance of the let definitions being elaborated at one type
    , _where :: String                             -- ^ (JS-d3) the top level definition being elaborated, for a refusal
    , _unions :: Unions                            -- ^ (JS-d3) the custom types the module can see, for `==` (scope 5)
    , _topVars :: Map.Map String String            -- ^ (JS-d3) the variables of the top level definition: unique name to its name in the scheme
    , _letIds :: Map.Map N.Name String             -- ^ (JS-d3) the let definitions in scope, by name: their ids in the facts
    , _letVars :: Map.Map String String            -- ^ (JS-d3) the variables the let definitions in scope are generalized over: their ids
    , _encl :: String                              -- ^ (JS-d3) the id of the top level definition (`pkg:Module.name`)
    }


-- | (JS-d3) the custom types a module can see: type id to its variables and the argument types of its constructors
type Unions =
  Map.Map String ([String], [[Can.Type]])


data St =
  St
    { _fresh :: !Int
    , _uses :: !Int
    , _bad :: !Bool
    , _refused :: [String]
    , _hoisted :: Map.Map String (N.Name, Can.Expr)  -- ^ (rule 3) the constant closures, by their text
    , _trace :: [String]                             -- ^ (risk 1) the choices of memberAt, last first
    , _troubles :: !Int                              -- ^ (JS-d3) unresolved uses and refusals so far (a let tried at its instances)
    , _inferredDone :: [N.Name]                      -- ^ (JS-d3) the inferred definitions given hidden parameters
    , _requests :: [(String, String, Maybe R.TType)] -- ^ (JS-d3) members not found at a variable: unique name, member, member type
    , _eqFacts :: [EqCheck.Fact]                     -- ^ (JS-d3, scope 5) the facts of the `eq` check
    }


type M = State St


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


-- (JS-d3) a member not found at a variable: asked for (elabTop maps the requirements of an inferred scheme with it)
request :: String -> R.TType -> Maybe R.TType -> M ()
request member subject memberType =
  case R.strip subject of
    R.TVar n _ _ -> modify' (\st -> st { _requests = (n, member, memberType) : _requests st })
    _ -> return ()


freshHidden :: M N.Name
freshHidden =
  do  st <- get
      put st { _fresh = _fresh st + 1 }
      return (fromChars ("jsd$h" ++ show (_fresh st)))


-- the names a pattern binds are monomorphic (they hide a let definition of the same name)
bindPatterns :: [Can.Pattern] -> Env -> Env
bindPatterns patterns env =
  env { _locals = foldr (\n -> Map.insert n Nothing) (_locals env) (concatMap patternNames patterns) }


patternNames :: Can.Pattern -> [N.Name]
patternNames (A.At _ pattern) =
  case pattern of
    Can.PVar n -> [n]
    Can.PAlias p n -> n : patternNames p
    Can.PRecord fs -> fs
    Can.PPair a b -> patternNames a ++ patternNames b
    Can.PTriple a b c -> patternNames a ++ patternNames b ++ patternNames c
    Can.PList ps -> concatMap patternNames ps
    Can.PCons a b -> patternNames a ++ patternNames b
    Can.PCtor { Can._p_args = args } -> concatMap (\(Can.PatternCtorArg _ _ p) -> patternNames p) args
    _ -> []


-- a let definition: its recorded scheme (the type of the definition, with the variables it is generalized over)
bindDef :: Env -> Can.Def -> Env
bindDef env def =
  let
    A.At region name =
      case def of
        Can.Def n _ _ -> n
        Can.TypedDef n _ _ _ _ -> n
    scheme = fmap (substT (_subst env)) (Map.lookup (Recorder.defKey region name) (R._defs (_typed env)))
    lid = letId env region name
    generalized = maybe [] (\sc -> [ n | (n, R.KAny) <- R.tvars sc, Map.notMember n (_topVars env) ]) scheme
  in
  env { _locals = Map.insert name scheme (_locals env)
      , _letIds = Map.insert name lid (_letIds env)
      , _letVars = foldr (\n -> Map.insert n lid) (_letVars env) generalized
      }


-- (JS-d3) the id of a let definition in the facts: `pkg:Module.top/name@line`
letId :: Env -> A.Region -> N.Name -> String
letId env region name =
  _encl env ++ "/" ++ N.toChars name ++ "@" ++ show (A.startLine region)


defNameOf :: Can.Def -> A.Located N.Name
defNameOf def =
  case def of
    Can.Def n _ _ -> n
    Can.TypedDef n _ _ _ _ -> n


-- | (risk 2) a let definition generalized over a restricted variable (`number`, `comparable`, `appendable`) that a use
-- gives a type Elm's kernels do not handle (`let lt = (<=) in lt (Money 4) (Money 5)`): when every use gives it the same
-- instance, its body is elaborated at that instance and the name is monomorphic in the rest; otherwise Nothing (the uses
-- stay unresolved, refused)
letInstance :: Env -> Can.Def -> Can.Expr -> Maybe R.Subst
letInstance env def rest =
  do  let A.At region name = defNameOf def
      scheme <- fmap (substT (_subst env)) (Map.lookup (Recorder.defKey region name) (R._defs (_typed env)))
      if not (hasSuper scheme) then Nothing else Just ()
      insts <- mapM (nodeType env) (usesOf name rest)
      substs <- either (const Nothing) Just (mapM (R.matchT scheme) insts)
      let fine s = all (uncurry superOk) (superBindings scheme s)
      case substs of
        s : others
          | not (all fine substs)
          , all (sameOn scheme s) others ->
              Just (Map.filterWithKey (\v _ -> v `elem` map fst (R.tvars scheme)) s)
        _ -> Nothing
  where
    sameOn scheme a b =
      all (\(v, _) -> case (Map.lookup v a, Map.lookup v b) of { (Just x, Just y) -> R.eqT x y; (Nothing, Nothing) -> True; _ -> False }) (R.tvars scheme)


-- the uses of a local name (Elm has no shadowing, so every `VarLocal name` is this definition)
usesOf :: N.Name -> Can.Expr -> [Can.Expr]
usesOf name located@(A.At _ expr) =
  case expr of
    Can.VarLocal n | n == name -> [located]
    _ -> concatMap (usesOf name) (children expr)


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


-- the uses grouped by their instance (equal on the variables of the scheme), in the order of their first use
groupBySubst :: [String] -> [(A.Region, R.Subst)] -> [(R.Subst, [A.Region])]
groupBySubst vars =
  foldl add []
  where
    add groups (r, s) =
      case break (same s . fst) groups of
        (before, (s', rs) : after) -> before ++ (s', rs ++ [r]) : after
        _ -> groups ++ [(s, [r])]
    same a b =
      all (\v -> case (Map.lookup v a, Map.lookup v b) of { (Just x, Just y) -> R.eqT x y; (Nothing, Nothing) -> True; _ -> False }) vars


renameDef :: N.Name -> Can.Def -> Can.Def
renameDef new def =
  case def of
    Can.Def (A.At r _) args b -> Can.Def (A.At r new) args b
    Can.TypedDef (A.At r _) free args b t -> Can.TypedDef (A.At r new) free args b t


-- the uses of `name` at the regions of the map, renamed (Elm has no shadowing)
renameUses :: N.Name -> Map.Map A.Region N.Name -> Can.Expr -> Can.Expr
renameUses name renames =
  go
  where
    go (A.At r expr) =
      A.At r $
        case expr of
          Can.VarLocal n | n == name, Just new <- Map.lookup r renames -> Can.VarLocal new
          Can.List es -> Can.List (map go es)
          Can.Negate e -> Can.Negate (go e)
          Can.Binop a b c d l x -> Can.Binop a b c d (go l) (go x)
          Can.Lambda ps e -> Can.Lambda ps (go e)
          Can.Call f as -> Can.Call (go f) (map go as)
          Can.If bs e -> Can.If (map (\(c, x) -> (go c, go x)) bs) (go e)
          Can.Let d e -> Can.Let (goDef d) (go e)
          Can.LetRec ds e -> Can.LetRec (map goDef ds) (go e)
          Can.LetDestruct p x e -> Can.LetDestruct p (go x) (go e)
          Can.Case e bs -> Can.Case (go e) [ Can.CaseBranch p (go b) | Can.CaseBranch p b <- bs ]
          Can.Access e f -> Can.Access (go e) f
          Can.Update n e fs -> Can.Update n (go e) (fmap (\(Can.FieldUpdate fr x) -> Can.FieldUpdate fr (go x)) fs)
          Can.Record fs -> Can.Record (fmap go fs)
          Can.Pair a b -> Can.Pair (go a) (go b)
          Can.Triple a b c -> Can.Triple (go a) (go b) (go c)
          _ -> expr
    goDef def =
      case def of
        Can.Def n args b -> Can.Def n args (go b)
        Can.TypedDef n free args b t -> Can.TypedDef n free args (go b) t


-- the body of a let definition sees its own arguments as monomorphic names
elabLocalDef :: Env -> Can.Def -> M Can.Def
elabLocalDef env def =
  elabDef env def


isVar :: Can.Expr_ -> Bool
isVar expr =
  case expr of
    Can.VarLocal _ -> True
    Can.VarTopLevel _ _ -> True
    Can.VarForeign _ _ _ -> True
    Can.VarOperator _ _ _ _ -> True
    _ -> False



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


fresh :: M N.Name
fresh =
  do  st <- get
      put st { _fresh = _fresh st + 1 }
      return (fromChars ("jsd$" ++ show (_fresh st)))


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


unresolved :: M ()
unresolved =
  modify' (\st -> st { _bad = True, _troubles = _troubles st + 1 })


refuse :: String -> M ()
refuse text =
  modify' (\st -> st { _refused = text : _refused st, _troubles = _troubles st + 1 })


counted :: M ()
counted =
  modify' (\st -> st { _uses = _uses st + 1 })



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


-- EQUALITY (JS-d3, scope 5)


-- | a fact of the `eq` check (Ficus.JsEqCheck)
fact :: EqCheck.Fact -> M ()
fact f =
  modify' (\st -> st { _eqFacts = f : _eqFacts st })


-- | a let definition that compares at its own variable: tried at its instances (letCopies), not refused
softTrouble :: M ()
softTrouble =
  modify' (\st -> st { _troubles = _troubles st + 1 })


-- | the facts of a use of a top level function (not `==` itself, whose facts are eqHead's)
recordGlobal :: Env -> ModuleName.Canonical -> N.Name -> Can.Type -> Maybe R.TType -> M ()
recordGlobal env home name t inst
  | Selectors.isAttachedHome home = return ()
  | home == ModuleName.basics && N.toChars name `elem` ["eq", "neq"] = return ()
  | otherwise = recordUse env (Members.homeChars home ++ "." ++ N.toChars name) (R.canToTType (maybe t fst (Constraints.unwrap t))) inst


-- | the facts of a use of the function `callee` (its scheme, the instance of the use): `Reach` for a variable it gives a
-- type with its own `eq`, `Flow` for a variable of the enclosing definition (or of a let definition) it passes on
recordUse :: Env -> String -> R.TType -> Maybe R.TType -> M ()
recordUse env callee scheme inst =
  case inst >>= \i -> either (const Nothing) Just (R.matchT scheme i) of
    Nothing -> return ()
    Just s -> recordSubst env callee scheme s


recordSubst :: Env -> String -> R.TType -> R.Subst -> M ()
recordSubst env callee scheme s =
  mapM_ one [ (v, t) | (v, R.KAny) <- R.tvars scheme, Just t <- [Map.lookup v s] ]
  where
    one (v, t) =
      do  mapM_ (\d -> fact (EqCheck.Reach (_encl env) callee v d)) (eqTypeIn env t)
          mapM_ (flowFrom v) [ n | (n, R.KAny) <- R.tvars t ]
    flowFrom v n
      | Just a <- Map.lookup n (_topVars env) = fact (EqCheck.Flow (_encl env) (_encl env) a callee v)
      | Just lid <- Map.lookup n (_letVars env) = fact (EqCheck.Flow (_encl env) lid n callee v)
      | otherwise = return ()


data EqF
  = Structural            -- ^ Elm's `==` gives C's answer
  | EqFn Can.Expr         -- ^ this function (of two arguments) does
  | Cannot String         -- ^ neither (why)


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
                  | Just lid <- Map.lookup n (_letVars env) -> fact (EqCheck.At (_encl env) lid n) >> softTrouble >> return Structural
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


isCoreType :: String -> String -> ModuleName.Canonical -> T.Name -> Bool
isCoreType m tipe (ModuleName.Canonical p h) n =
  p == Pkg.core && Module.toChars h == m && T.nameToChars n == tipe


hasMember :: Env -> ModuleName.Canonical -> T.Name -> String -> Bool
hasMember env h n member =
  maybe False (Map.member (fromChars member)) (Map.lookup (Members.typeId h n) (_table env))


-- | the first type with its own `eq` that a value of the type `t` can hold (through the constructors of custom types)
eqTypeIn :: Env -> R.TType -> Maybe String
eqTypeIn env =
  go Set.empty
  where
    go seen t =
      case R.strip t of
        t'@(R.TCon h n args)
          | hasMember env h n "eq" -> Just (typeText t')
          | otherwise ->
              let
                tid = Members.typeId h n
                fields =
                  case Map.lookup tid (_unions env) of
                    Just (vars, ctors) | Set.notMember tid seen ->
                      let s = Map.fromList (zip vars args) in
                      [ substT s (R.canToTType ct) | ct <- concat ctors ]
                    _ -> []
              in
              firstJust (map (go seen) args ++ map (go (Set.insert tid seen)) fields)
        R.TPair a b -> firstJust [go seen a, go seen b]
        R.TTriple a b c -> firstJust [go seen a, go seen b, go seen c]
        R.TRecord fs e -> firstJust (map (go seen) (Map.elems fs ++ Maybe.maybeToList e))
        _ -> Nothing
    firstJust = Maybe.listToMaybe . Maybe.catMaybes


typeText :: R.TType -> String
typeText t =
  case R.strip t of
    R.TCon h n [] -> Module.toChars (ModuleName._module h) ++ "." ++ T.nameToChars n
    R.TCon h n args -> Module.toChars (ModuleName._module h) ++ "." ++ T.nameToChars n ++ " " ++ unwords (map paren args)
    R.TPair a b -> "( " ++ typeText a ++ ", " ++ typeText b ++ " )"
    R.TTriple a b c -> "( " ++ typeText a ++ ", " ++ typeText b ++ ", " ++ typeText c ++ " )"
    R.TRecord _ _ -> "a record"
    R.TVar n _ _ -> takeWhile (/= '#') n
    _ -> "a type"
  where
    paren x = case R.strip x of { R.TCon _ _ (_ : _) -> "(" ++ typeText x ++ ")"; _ -> typeText x }


-- | (JS-d3) the custom types of the module and of its imports
unionsOf :: Map.Map Module.Name I.Interface -> Can.Module -> Unions
unionsOf ifaces modul@(Can.Module home _ _ _ unions _ _ _) =
  Map.fromList $
    -- (JS-c2) the overlay's Vector, when the module sees it (isVectorT)
    [ (vectorKey, ([Members.typeId vhome (T.nameFromString (S.fromChars "Vector"))], [])) | Just vhome <- [JsVecElab.overlayHome ifaces modul] ]
    ++ [ (Members.typeId home n, entry u) | (n, u) <- Map.toList unions ]
    ++ [ (Members.typeId (ModuleName.Canonical (I._home iface) m) n, entry (unionOf u))
       | (m, iface) <- Map.toList ifaces, (n, u) <- Map.toList (I._unions iface) ]
  where
    entry (Can.Union vars alts _ _) = (map TV.varToChars vars, [ args | Can.Ctor _ _ _ args <- alts ])
    unionOf u = case u of { I.OpenUnion c -> c; I.ClosedUnion c -> c; I.PrivateUnion c -> c }


-- | (JS-c2) the key of the overlay's Vector in Unions (not a type id: those have a module part)
vectorKey :: String
vectorKey =
  "$vector"


-- | (JS-c2) is the type the overlay's Vector? (`==` and `compare` through its elements, as C's vectorEq and vectorCmp)
isVectorT :: Env -> R.TType -> Bool
isVectorT env t =
  case (R.strip t, Map.lookup vectorKey (_unions env)) of
    (R.TCon h n [_], Just ([tid], _)) -> tid == Members.typeId h n
    _ -> False


isVectorHome :: Env -> ModuleName.Canonical -> Bool
isVectorHome env home =
  isVectorT env (R.TCon home (T.nameFromString (S.fromChars "Vector")) [R.TVar "a" R.KAny False])


-- | (JS-c2) the type `Vector.sort` (its element) or `Vector.sortBy` (its key) compares, from the instance type
sortKey :: R.TType -> Maybe R.TType
sortKey i =
  case R.strip i of
    R.TFun f _ | R.TFun _ k <- R.strip f -> Just k
    R.TFun v _ | R.TCon _ _ [e] <- R.strip v -> Just e
    _ -> Nothing


-- the `Basics` functions that stand for a member (AST.WellKnown.operatorMember) and the two the C overlay defines through
-- `compare` (`max`, `min` and `clamp` too, JS-d2)
basicsMembers :: [(String, String)]
basicsMembers =
  [ ("add", "add"), ("sub", "sub"), ("mul", "mul"), ("pow", "pow"), ("negate", "neg"), ("abs", "abs")
  , ("fdiv", "div"), ("idiv", "idiv"), ("modBy", "mod"), ("remainderBy", "rem"), ("append", "append")
  , ("lt", "lt"), ("gt", "gt"), ("le", "le"), ("ge", "ge"), ("compare", "compare")
  , ("max", "max"), ("min", "min"), ("clamp", "clamp")
  ]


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


-- (JS-d3, scope 2) a list or a tuple: compared through the members of its parts
isContainer :: R.TType -> Bool
isContainer t =
  case t of
    R.TCon h _ [_] -> h == ModuleName.list
    R.TPair _ _ -> True
    R.TTriple _ _ _ -> True
    _ -> False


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


isCustomOrVar :: R.TType -> Bool
isCustomOrVar t =
  case t of
    R.TCon th tn _ -> not (builtinHead th tn)
    R.TVar _ _ _ -> True
    _ -> False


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


varExpr :: Env -> A.Region -> ModuleName.Canonical -> N.Name -> Can.Expr_
varExpr env _ home name =
  if home == _home env then Can.VarTopLevel home name else Can.VarForeign home name dummy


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


-- (risk 1) a line of the trace (Ficus.ResolveTrace), only when it is on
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
        _ -> Nothing
  | member == "compare" && validFor "compare" t = Just (basics "compare")
  | member == "append" && validFor "append" t = Just (basics "append")
  | member == "eq" && noFunctions t = Just (basics "eq")
  | otherwise = Nothing


varMembers :: [(R.Kind, [String])]
varMembers =
  [ (R.KNumber, ["add", "sub", "mul", "pow", "neg", "abs", "compare", "eq", "zero", "fromInt"])
  , (R.KComparable, ["compare", "eq"]), (R.KCompAppend, ["compare", "eq", "append"]), (R.KAppendable, ["append", "eq"]) ]


basics :: String -> Can.Expr_
basics name =
  Can.VarForeign ModuleName.basics (fromChars name) dummy


dummy :: Can.Annotation
dummy =
  Can.Forall Map.empty Can.TUnit



-- TYPES


nodeType :: Env -> Can.Expr -> Maybe R.TType
nodeType env (A.At region expr) =
  fmap (substT (_subst env)) (Map.lookup (Recorder.exprKey region expr) (R._nodes (_typed env)))


valueType :: Env -> Can.Expr -> Maybe R.TType
valueType env (A.At region expr) =
  fmap (substT (_subst env)) (Map.lookup (Recorder.valueKey region expr) (R._nodes (_typed env)))


-- (risk 2) a recorded type at the instance of the let definitions being elaborated at one type
substT :: R.Subst -> R.TType -> R.TType
substT s t0 =
  if Map.null s then t0 else go t0
  where
    go t =
      case t of
        R.TVar n _ _ -> Map.findWithDefault t n s
        R.TCon h n as -> R.TCon h n (map go as)
        R.TFun a b -> R.TFun (go a) (go b)
        R.TRecord fs e -> R.TRecord (Map.map go fs) (fmap go e)
        R.TPair a b -> R.TPair (go a) (go b)
        R.TTriple a b c -> R.TTriple (go a) (go b) (go c)
        R.TAlias h n args real -> R.TAlias h n [ (v, go x) | (v, x) <- args ] (go real)
        _ -> t



-- LITERALS


-- | the sized type of a type (JS-b: Word64 too)
sizedOf :: R.TType -> Maybe Sized.Sized
sizedOf t =
  case R.strip t of
    R.TCon h n [] | Just s <- Sized.sizedOfTypeId (Members.typeId h n) -> Just s
    _ -> Nothing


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


firstArg :: R.TType -> Maybe R.TType
firstArg t =
  case R.strip t of
    R.TFun a _ -> Just a
    _ -> Nothing


-- the variables of a scheme that Elm restricts (`number`, `comparable`, `appendable`, `compappend`) and what the use binds them to
superBindings :: R.TType -> R.Subst -> [(R.Kind, R.TType)]
superBindings scheme s =
  [ (k, t) | (v, k) <- R.tvars scheme, k /= R.KAny, Just t <- [Map.lookup v s] ]


hasSuper :: R.TType -> Bool
hasSuper scheme =
  any ((/= R.KAny) . snd) (R.tvars scheme)


superOk :: R.Kind -> R.TType -> Bool
superOk kind t =
  case kind of
    R.KAny -> True
    R.KNumber -> validFor "add" t
    R.KComparable -> validFor "compare" t
    R.KAppendable -> validFor "append" t
    R.KCompAppend -> validFor "compare" t && validFor "append" t


-- | is `t` a type at which Elm's own definition is the member (JavaScript needs no elaboration)?  A type variable of
-- the right kind counts (Elm's kernels dispatch at run time); a rigid variable of no kind does not (rule 2).
validFor :: String -> R.TType -> Bool
validFor member t0 =
  let t = R.strip t0 in
  case member of
    _ | member `elem` ["add", "sub", "mul", "pow", "neg", "abs"] ->
          isBasics "Int" t || isBasics "Float" t || varOf [R.KNumber] t
    "div" -> isBasics "Float" t
    _ | member `elem` ["idiv", "mod", "rem"] -> isBasics "Int" t
    "append" ->
      isString t || isList t || varOf [R.KAppendable, R.KCompAppend] t
    _ | member `elem` ["compare", "lt", "gt", "le", "ge", "max", "min", "clamp"] ->
          comparable t
    _ -> False
  where
    comparable t =
      case R.strip t of
        R.TCon h n [x] | h == ModuleName.list && T.nameToChars n == "List" -> comparable x
        R.TPair a b -> comparable a && comparable b
        R.TTriple a b c -> comparable a && comparable b && comparable c
        t' -> isBasics "Int" t' || isBasics "Float" t' || isString t' || isChar t' || varOf [R.KNumber, R.KComparable, R.KCompAppend] t'


varOf :: [R.Kind] -> R.TType -> Bool
varOf kinds t =
  case t of
    R.TVar _ k _ -> k `elem` kinds
    _ -> False


isBasics :: String -> R.TType -> Bool
isBasics name t =
  case t of
    R.TCon h n [] -> h == ModuleName.basics && T.nameToChars n == name
    _ -> False


isString :: R.TType -> Bool
isString t =
  case t of
    R.TCon h n [] -> h == ModuleName.string && T.nameToChars n == "String"
    _ -> False


isChar :: R.TType -> Bool
isChar t =
  case t of
    R.TCon h n [] -> h == ModuleName.char && T.nameToChars n == "Char"
    _ -> False


isList :: R.TType -> Bool
isList t =
  case t of
    R.TCon h n [_] -> h == ModuleName.list && T.nameToChars n == "List"
    _ -> False


-- the heads that are not custom types: Int, Float, String, Char, List (a custom type of elm/core such as Maybe is a
-- container: comparable only through A4b's gate, so it stays refused)
builtinHead :: ModuleName.Canonical -> T.Name -> Bool
builtinHead h n =
  (h, T.nameToChars n) `elem`
    [ (ModuleName.basics, "Int"), (ModuleName.basics, "Float"), (ModuleName.string, "String"), (ModuleName.char, "Char")
    , (ModuleName.list, "List") ]


noFunctions :: R.TType -> Bool
noFunctions t =
  case R.strip t of
    R.TFun _ _ -> False
    R.TCon _ _ as -> all noFunctions as
    R.TRecord fs e -> all noFunctions (Map.elems fs) && maybe True noFunctions e
    R.TPair a b -> noFunctions a && noFunctions b
    R.TTriple a b c -> all noFunctions [a, b, c]
    -- a variable of a kind is never a function; a flexible one is a part the program never fixes (`same [] []`); a rigid
    -- one is a type variable of the enclosing definition (rule 2)
    R.TVar _ kind rigid -> kind /= R.KAny || not rigid
    R.TUnit -> True
    _ -> False



-- THE OBJECT GRAPH


stampName :: N.Name
stampName =
  fromChars "$jsElab2"


refusalPrefix :: String
refusalPrefix = "$jsRefuse$"


-- | the stamp, a refusal marker for each constrained call that was not elaborated, and (JS-d3) the facts of the `eq`
-- check (nodes nothing depends on: the JavaScript output never emits them)
stamp :: ModuleName.Canonical -> [String] -> [EqCheck.Fact] -> Opt.LocalGraph -> Opt.LocalGraph
stamp home refusals facts (Opt.LocalGraph main nodes fields) =
  Opt.LocalGraph main (foldr (\n -> Map.insert (Opt.Global home n) (Opt.Define Opt.Unit Set.empty)) nodes names) fields
  where
    names = stampName : map (fromChars . (refusalPrefix ++)) refusals ++ zipWith EqCheck.factName [1 ..] facts


isRefusal :: N.Name -> Bool
isRefusal name =
  refusalPrefix `List.isPrefixOf` N.toChars name


refusalText :: N.Name -> String
refusalText name =
  drop (length refusalPrefix) (N.toChars name)


-- | may the JavaScript output keep this refused node?  Only a constrained definition (a function, not a marker) of a
-- stamped module that only stamped modules refer to: every call of it was elaborated (rule 1).  (JS-d3) The module may
-- be one of a package: its nodes and its stamp are in the graph of the packages.
allowed :: Map.Map Opt.Global Opt.Node -> Map.Map Module.Name Opt.LocalGraph -> Opt.Global -> Bool
allowed foreignNodes locals global@(Opt.Global home@(ModuleName.Canonical _ m) _) =
  Maybe.fromMaybe False $
    do  (nodes, node0) <-
          case Map.lookup m locals of
            Just (Opt.LocalGraph _ ns _) | Map.member global ns -> fmap ((,) ns) (Map.lookup global ns)
            _ -> fmap ((,) foreignNodes) (Map.lookup global foreignNodes)
        -- (JS-d2) a recursive definition (a member that calls itself at its own type) is a link to its cycle
        let node = case node0 of { Opt.Link g -> Map.findWithDefault node0 g nodes; _ -> node0 }
        return (stampedHome home && isDefinition node && all foreignOk (Map.toList foreignNodes) && all localOk (Map.elems locals))
  where
    stampedHome h@(ModuleName.Canonical _ hm) =
      Map.member (Opt.Global h stampName) foreignNodes
        || maybe False (\(Opt.LocalGraph _ ns _) -> Map.member (Opt.Global h stampName) ns) (Map.lookup hm locals)

    isDefinition node =
      case node of
        Opt.Define (Opt.Function _ _) _ -> True
        Opt.DefineTailFunc _ _ _ -> True
        Opt.Cycle _ _ _ _ -> True
        Opt.Define _ _ -> False
        _ -> False

    foreignOk (Opt.Global h _, node) =
      not (refersTo node) || stampedHome h

    localOk (Opt.LocalGraph _ nodes _) =
      stamped nodes || not (any refersTo (Map.elems nodes))

    stamped nodes =
      any (\(Opt.Global _ n) -> n == stampName) (Map.keys nodes)

    refersTo node =
      Set.member global (depsOf node)


depsOf :: Opt.Node -> Set.Set Opt.Global
depsOf node =
  case node of
    Opt.Define _ deps -> deps
    Opt.DefineTailFunc _ _ deps -> deps
    Opt.Cycle _ _ _ deps -> deps
    Opt.PortIncoming _ deps -> deps
    Opt.PortOutgoing _ deps -> deps
    _ -> Set.empty



-- HELPERS


fromChars :: String -> N.Name
fromChars =
  N.fromString . S.fromChars

