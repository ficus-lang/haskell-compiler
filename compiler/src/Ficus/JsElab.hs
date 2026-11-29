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
-- Every other use at a custom type (rules 2, 3 and 5: slices JS-d2, JS-d3) stays refused: a `$customOperators` marker
-- (operators, literals, containers) or a refusal marker `$jsRefuse$text` (a constrained call) in the object graph.
-- The canonical module of the build (interface, docs, the C output) is not changed; only the objects are.
--
-- A module that went through here carries the stamp node `$jsElab1`.  `allowed` lets the JavaScript output call a
-- constrained definition only when its module and every module that refers to it have the stamp, so an object file
-- written by an older compiler (no stamp: calls without the hidden arguments) is refused, never run (risk 6).
module Ficus.JsElab
  ( needed
  , Result(..)
  , elaborate
  , stamp
  , isRefusal
  , refusalText
  , allowed
  )
  where


import Control.Monad.State.Strict (State, runState, get, put, modify')
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set

import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Members as Members
import qualified AST.Optimized as Opt
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Data.Index as Index
import qualified Elm.ModuleName as ModuleName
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
needed :: [Opt.Global] -> Can.Module -> Bool
needed refused (Can.Module _ _ _ decls _ _ _ _) =
  not (null refused) || any defUses (defsOf decls)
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
    }


-- | the member table of the module (Type.Members.toTable), the annotations of its top level definitions (constrained
-- ones as `$where` schemes), the recorded types
elaborate :: Map.Map String (Map.Map N.Name (Maybe Can.Annotation)) -> Map.Map N.Name Can.Annotation -> R.Typed -> Can.Module -> Result
elaborate table annotations typed modul@(Can.Module home _ _ decls _ _ _ _) =
  let
    env = Env home table annotations typed Map.empty
    (decls', st) = runState (elabDecls env decls) (St 0 0 False [])
  in
  Result (modul { Can._decls = decls' }) (_uses st) (_bad st) (List.nub (reverse (_refused st)))


data Env =
  Env
    { _home :: ModuleName.Canonical
    , _table :: Map.Map String (Map.Map N.Name (Maybe Can.Annotation))
    , _annotations :: Map.Map N.Name Can.Annotation
    , _typed :: R.Typed
    , _locals :: Map.Map N.Name (Maybe R.TType)    -- ^ the scheme of a let definition (Nothing: a monomorphic name)
    }


data St =
  St
    { _fresh :: !Int
    , _uses :: !Int
    , _bad :: !Bool
    , _refused :: [String]
    }


type M = State St


elabDecls :: Env -> Can.Decls -> M Can.Decls
elabDecls env decls =
  case decls of
    Can.Declare d rest -> Can.Declare <$> elabDef env d <*> elabDecls env rest
    Can.DeclareRec d ds rest -> Can.DeclareRec <$> elabDef env d <*> mapM (elabDef env) ds <*> elabDecls env rest
    Can.SaveTheEnvironment -> return Can.SaveTheEnvironment


elabDef :: Env -> Can.Def -> M Can.Def
elabDef env def =
  case def of
    Can.Def name args body ->
      Can.Def name args <$> elabExpr (bindPatterns args env) body
    Can.TypedDef name free args body tipe ->
      Can.TypedDef name free args <$> elabExpr (bindPatterns (map fst args) env) body <*> pure tipe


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
    scheme = Map.lookup (Recorder.defKey region name) (R._defs (_typed env))
  in
  env { _locals = Map.insert name scheme (_locals env) }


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
          h <- classify env region home name (R.canToTType scheme) Nothing inst
          case h of
            Keep -> return (at (Can.Binop op home name (Can.Forall fv scheme) l' r'))
            _ -> applyHead region (at (Can.VarForeign home name (Can.Forall fv scheme))) h [l', r']

    Can.Negate e ->
      do  e' <- elabExpr env e
          case nodeType env located of
            Just t | not (validFor "neg" t) ->
              do  h <- opHead env region (ModuleName.basics, N.negate) "neg" t
                  case h of
                    Keep -> return (at (Can.Negate e'))
                    _ -> applyHead region (at (Can.Negate e')) h [e']
            _ -> return (at (Can.Negate e'))

    Can.Int _ ->
      do  case nodeType env located of
            Just t | not (validFor "add" t) -> unresolved
            _ -> return ()
          return located

    Can.Float _ ->
      do  case fmap R.strip (nodeType env located) of
            Just t | not (isBasics "Float" t) -> unresolved
            _ -> return ()
          return located

    _ | isVar expr ->
      do  (func', h) <- headOf env located
          applyHead region func' h []

    Can.List es -> at . Can.List <$> mapM (elabExpr env) es
    Can.Lambda ps e -> at . Can.Lambda ps <$> elabExpr (bindPatterns ps env) e
    Can.If bs e -> at <$> (Can.If <$> mapM (\(c, x) -> (,) <$> elabExpr env c <*> elabExpr env x) bs <*> elabExpr env e)
    Can.Let d e ->
      do  let env' = bindDef env d
          d' <- elabLocalDef env d
          at . Can.Let d' <$> elabExpr env' e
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
          do  h <- classify env region (_home env) name scheme Nothing (nodeType env located)
              return (located, h)
        _ -> return (located, Keep)

    Can.VarTopLevel home name ->
      case Map.lookup name (_annotations env) of
        Just (Can.Forall _ t) ->
          do  h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
              return (located, h)
        Nothing -> return (located, Keep)

    Can.VarForeign home name (Can.Forall _ t) ->
      do  h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
          return (located, h)

    Can.VarOperator _ home name (Can.Forall _ t) ->
      do  h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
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


unresolved :: M ()
unresolved =
  modify' (\st -> st { _bad = True })


refuse :: String -> M ()
refuse text =
  modify' (\st -> st { _refused = text : _refused st })


counted :: M ()
counted =
  modify' (\st -> st { _uses = _uses st + 1 })



-- CLASSIFY A USE


-- | a use of `home.name` whose scheme (its full type) is `scheme` (`constrained`: the written `$where` scheme, if the
-- name has one) at the recorded instance `inst`
classify :: Env -> A.Region -> ModuleName.Canonical -> N.Name -> R.TType -> Maybe Can.Type -> Maybe R.TType -> M Head
classify env region home name scheme written inst =
  case (written >>= Constraints.unwrap, inst) of
    -- (A5a) an inferred scheme has no hidden parameters: its marker refuses it (rule 5, JS-d3)
    (Just _, _) | maybe False Constraints.isInferred written -> return Keep

    (Just (real, required), Just i) ->
      do  let subst = either (const Nothing) Just (R.matchT (R.canToTType real) i)
          hidden <- mapM (hiddenArg env subst) required
          case sequence hidden of
            Just hs | Just s <- subst, all (uncurry superOk) (superBindings (R.canToTType real) s) ->
              do  counted
                  return (Prefix (A.At region (varExpr env region home name)) hs)
            _ ->
              do  refuse (Module.toChars (ModuleName._module home) ++ "." ++ Members.displayName name
                          ++ " (its members are not known at a type here: a type variable or a member with requirements, slice JS-d2)")
                  return Keep

    (Just _, Nothing) ->
      do  refuse (Module.toChars (ModuleName._module home) ++ "." ++ Members.displayName name ++ " (no recorded type)")
          return Keep

    (Nothing, _) | home == ModuleName.basics, Just member <- lookup (N.toChars name) basicsMembers ->
      case inst >>= firstArg of
        Just t | not (validFor member t) -> opHead env region (home, name) member t
        _ -> return Keep

    (Nothing, _) | hasSuper scheme ->
      case inst >>= \i -> either (const Nothing) Just (R.matchT scheme i) of
        Just s | all (uncurry superOk) (superBindings scheme s) -> return Keep
        _ -> unresolved >> return Keep

    _ -> return Keep


-- the `Basics` functions that stand for a member (AST.WellKnown.operatorMember) and the two the C overlay defines through
-- `compare`; `max`, `min` and `clamp` at a custom type are slice JS-d2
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
  case R.strip t of
    R.TCon th tn _ | not (builtinHead th tn) ->
      case member of
        _ | member `elem` ["lt", "gt", "le", "ge"] ->
              case memberOf env th tn "compare" of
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
                      return (Builder 2 (\xs -> at (Can.Call test [at (Can.Call (at cmp) xs), order])))
                Nothing -> unresolved >> return Keep

          | member `elem` ["max", "min", "clamp"] -> unresolved >> return Keep

          | otherwise ->
              case memberOf env th tn member of
                Just f -> counted >> return (Prefix (A.At region f) [])
                Nothing -> unresolved >> return Keep

    _ -> unresolved >> return Keep


-- | the function that is the member `member` of the custom type `home.tipe`: Nothing when the type does not have it or
-- when the member has requirements of its own (rule 3, slice JS-d2)
memberOf :: Env -> ModuleName.Canonical -> T.Name -> String -> Maybe Can.Expr_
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
        Just (Can.Forall _ t) | Constraints.isWrapped t -> Nothing
        Nothing -> Nothing
        _ -> Just (varExpr env A.zero home global)


varExpr :: Env -> A.Region -> ModuleName.Canonical -> N.Name -> Can.Expr_
varExpr env _ home name =
  if home == _home env then Can.VarTopLevel home name else Can.VarForeign home name dummy


-- | rule 1: the hidden argument for `a has m` at the type the use gives `a`
hiddenArg :: Env -> Maybe R.Subst -> Constraints.Required -> M (Maybe Can.Expr)
hiddenArg env subst (Constraints.Required member subject _) =
  return $
    do  s <- subst
        v <- case subject of { Can.TVar v -> Just v; _ -> Nothing }
        t <- Map.lookup (tvChars v) s
        e <- memberAt env (N.toChars member) t
        return (A.At A.zero e)
  where
    tvChars v = TV.varToChars v


-- | the member `member` at the exact type `t`: the written member of a custom type, the definition of elm/core that is
-- the member of a built-in type (AST.WellKnown.builtinHas), Nothing at a type variable (rule 2) or otherwise
memberAt :: Env -> String -> R.TType -> Maybe Can.Expr_
memberAt env member t =
  case R.strip t of
    R.TCon th tn _ | not (builtinHead th tn) ->
      case memberOf env th tn member of
        Just f -> Just f
        -- the structural `==` of a custom type without an `eq` member (a module that defines one is refused)
        Nothing | member == "eq" && Map.notMember (fromChars "eq") (Map.findWithDefault Map.empty (Members.typeId th tn) (_table env)) -> Just (basics "eq")
        Nothing -> Nothing
    t' ->
      builtinMember member t'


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
  Map.lookup (Recorder.exprKey region expr) (R._nodes (_typed env))


valueType :: Env -> Can.Expr -> Maybe R.TType
valueType env (A.At region expr) =
  Map.lookup (Recorder.valueKey region expr) (R._nodes (_typed env))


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
  fromChars "$jsElab1"


refusalPrefix :: String
refusalPrefix = "$jsRefuse$"


-- | the stamp, and a refusal marker for each constrained call that was not elaborated
stamp :: ModuleName.Canonical -> [String] -> Opt.LocalGraph -> Opt.LocalGraph
stamp home refusals (Opt.LocalGraph main nodes fields) =
  Opt.LocalGraph main (foldr (\n -> Map.insert (Opt.Global home n) (Opt.Define Opt.Unit Set.empty)) nodes (stampName : map (fromChars . (refusalPrefix ++)) refusals)) fields


isRefusal :: N.Name -> Bool
isRefusal name =
  refusalPrefix `List.isPrefixOf` N.toChars name


refusalText :: N.Name -> String
refusalText name =
  drop (length refusalPrefix) (N.toChars name)


-- | may the JavaScript output keep this refused node?  Only a constrained definition (a function, not a marker) of a
-- stamped module that only stamped modules refer to: every call of it was elaborated (rule 1).
allowed :: Map.Map Opt.Global Opt.Node -> Map.Map Module.Name Opt.LocalGraph -> Opt.Global -> Bool
allowed foreignNodes locals global@(Opt.Global (ModuleName.Canonical _ m) _) =
  Maybe.fromMaybe False $
    do  Opt.LocalGraph _ nodes _ <- Map.lookup m locals
        node <- Map.lookup global nodes
        return (stamped nodes && isDefinition node && not (any refersTo (Map.elems foreignNodes)) && all localOk (Map.elems locals))
  where
    stamped nodes =
      any (\(Opt.Global _ n) -> n == stampName) (Map.keys nodes)

    isDefinition node =
      case node of
        Opt.Define (Opt.Function _ _) _ -> True
        Opt.DefineTailFunc _ _ _ -> True
        Opt.Define _ _ -> False
        _ -> False

    localOk (Opt.LocalGraph _ nodes _) =
      stamped nodes || not (any refersTo (Map.elems nodes))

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

