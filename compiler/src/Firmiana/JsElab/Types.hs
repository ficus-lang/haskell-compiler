{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Types
  ( children
  , bindPatterns
  , letId
  , defNameOf
  , defBody
  , isCoreType
  , hasMember
  , typeText
  , unionsOf
  , isVectorT
  , isVectorHome
  , sortKey
  , basicsMembers
  , isContainer
  , isCustomOrVar
  , nodeType
  , valueType
  , substT
  , sizedOf
  , superBindings
  , hasSuper
  , superOk
  , validFor
  , isBasics
  , builtinHead
  , noFunctions
  )
  where


-- Firmiana.JsElab: types of nodes, predicates on types, superclass bindings and pattern names.


import qualified Data.Map as Map
import qualified AST.Canonical as Can
import qualified AST.Members as Members
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Firmiana.JsVecElab as JsVecElab
import qualified Firmiana.Mono.Sized as Sized
import qualified AST.Prim.Module as Module
import qualified AST.Prim.TypeVar as TV
import qualified Reporting.Annotation as A
import qualified String as S
import qualified Type.Readout as R
import qualified Type.Recorder as Recorder

import Firmiana.JsElab.Base (Env(..), Unions, fromChars)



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


-- the names a pattern binds are monomorphic (they hide a let definition of the same name)
bindPatterns :: [Can.Pattern] -> Env -> Env
bindPatterns patterns env =
  env { _locals = bind (_locals env), _allLocals = bind (_allLocals env) }
  where
    bind locals = foldr (\n -> Map.insert n Nothing) locals names
    names = concatMap patternNames patterns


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


-- (JS-d3) the id of a let definition in the facts: `pkg:Module.top/name@line`
letId :: Env -> A.Region -> N.Name -> String
letId env region name =
  _encl env ++ "/" ++ N.toChars name ++ "@" ++ show (A.startLine region)


defNameOf :: Can.Def -> A.Located N.Name
defNameOf def =
  case def of
    Can.Def n _ _ -> n
    Can.TypedDef n _ _ _ _ -> n


isCoreType :: String -> String -> ModuleName.Canonical -> T.Name -> Bool
isCoreType m tipe (ModuleName.Canonical p h) n =
  p == Pkg.core && Module.toChars h == m && T.nameToChars n == tipe


hasMember :: Env -> ModuleName.Canonical -> T.Name -> String -> Bool
hasMember env h n member =
  maybe False (Map.member (fromChars member)) (Map.lookup (Members.typeId h n) (_table env))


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


-- (JS-d3, scope 2) a list or a tuple: compared through the members of its parts
isContainer :: R.TType -> Bool
isContainer t =
  case t of
    R.TCon h _ [_] -> h == ModuleName.list
    R.TPair _ _ -> True
    R.TTriple _ _ _ -> True
    _ -> False


isCustomOrVar :: R.TType -> Bool
isCustomOrVar t =
  case t of
    R.TCon th tn _ -> not (builtinHead th tn)
    R.TVar _ _ _ -> True
    _ -> False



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
