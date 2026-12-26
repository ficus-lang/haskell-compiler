{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- | Firmiana JS-c2 (docs/JS-VECTOR-DESIGN.md section 1, "Choosing the kind"): the element kind of `Vector` on the JavaScript output.
--
-- A use of a kernel function of the overlay's `Vector` (Firmiana.JsVector.kindKernels) whose instance type (the recorder's) shows a
-- known element type with a typed kind (`Int`, `Int64`, `Float`, `Float64`: f64; the sized types: f32, i8 .. u64) is renamed to that
-- kind's copy, `fmnVec_<kind>_<name>`, which Firmiana.JsVector defines in the JavaScript copy of the overlay and redirects to the
-- kernel `_FmnVec_<kind>_<name>` of runtime/fmn_vector_kind.js. The element type is the one of the result when the result is a
-- vector (building functions, `map`, `indexedMap`), else the one of the first vector argument. Every other use (a type variable of
-- polymorphic code, `Bool`, `Char`, records ..) keeps the name: the `any` kernels, which work on every kind.
--
-- The overlay is told from a module `Vector` of the project by its interface: the type `Vector` whose only constructor is the
-- marker `FmnVectorBuiltin` (and a sized type by its marker, as Firmiana.Mono.Sized.sizedEnabled). A program without the overlay is not
-- touched, so an Elm module gets exactly what `Compile.compile` makes.
module Firmiana.JsVecElab
  ( overlayHome
  , isVectorType
  , needed
  , rewrite
  )
  where


import qualified Data.Map as Map
import qualified Data.Maybe as Maybe

import qualified AST.Canonical as Can
import qualified AST.Members as Members
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Firmiana.JsVector as JsVector
import qualified Firmiana.Mono.Overlay as Overlay
import qualified Firmiana.Mono.Sized as Sized
import qualified Reporting.Annotation as A
import qualified String as S
import qualified Type.Readout as R
import qualified Type.Recorder as Recorder



-- THE OVERLAY


-- | the home of the overlay's `Vector` when the module sees it (and is not that module)
overlayHome :: Map.Map Module.Name I.Interface -> Can.Module -> Maybe ModuleName.Canonical
overlayHome ifaces (Can.Module self _ _ _ _ _ _ _) =
  do  let m = Module.fromString (S.fromChars "Vector")
      iface <- Map.lookup m ifaces
      u <- Map.lookup (typeName "Vector") (I._unions iface)
      let home = ModuleName.Canonical (I._home iface) m
      if ctorNames u == [Overlay.vectorMarker] && home /= self then Just home else Nothing


ctorNames :: I.Union -> [String]
ctorNames u =
  let Can.Union _ alts _ _ = case u of { I.OpenUnion c -> c; I.ClosedUnion c -> c; I.PrivateUnion c -> c } in
  [ N.toChars n | Can.Ctor n _ _ _ <- alts ]


-- | is the type the overlay's `Vector` (of the home `overlayHome` gives)?
isVectorType :: ModuleName.Canonical -> ModuleName.Canonical -> T.Name -> Bool
isVectorType vhome h n =
  h == vhome && T.nameToChars n == "Vector"


-- | does the module use a kernel function of the overlay's `Vector`?
needed :: Map.Map Module.Name I.Interface -> Can.Module -> Bool
needed ifaces modul =
  case overlayHome ifaces modul of
    Nothing -> False
    Just vhome -> any (anyExpr (isKernelUse vhome)) (moduleBodies modul)


isKernelUse :: ModuleName.Canonical -> Can.Expr_ -> Bool
isKernelUse vhome expr =
  case expr of
    Can.VarForeign h n _ -> h == vhome && N.toChars n `elem` JsVector.kindKernels
    _ -> False



-- REWRITE


-- | rename the kernel uses at a known element type (the recorded types of the module, before any elaboration renamed a node)
rewrite :: Map.Map Module.Name I.Interface -> R.Typed -> Can.Module -> Can.Module
rewrite ifaces typed modul =
  case overlayHome ifaces modul of
    Nothing -> modul
    Just vhome -> modul { Can._decls = mapDecls (mapExpr (one vhome)) (Can._decls modul) }
  where
    one vhome region expr =
      case expr of
        Can.VarForeign h n ann
          | h == vhome, N.toChars n `elem` JsVector.kindKernels
          , Just t <- Map.lookup (Recorder.exprKey region expr) (R._nodes typed)
          , Just e <- elementOf vhome t
          , Just k <- kindOf ifaces e ->
              Can.VarForeign h (fromChars (JsVector.kindName k (N.toChars n))) ann
        _ -> expr


-- | the element type: of the result when it is a vector, else of the first vector argument
elementOf :: ModuleName.Canonical -> R.TType -> Maybe R.TType
elementOf vhome t =
  Maybe.listToMaybe (Maybe.mapMaybe vectorOf (result : args))
  where
    (args, result) = split (R.strip t)
    split x =
      case x of
        R.TFun a b -> let (as, r) = split (R.strip b) in (a : as, r)
        _ -> ([], x)
    vectorOf x =
      case R.strip x of
        R.TCon h n [e] | isVectorType vhome h n -> Just e
        _ -> Nothing


-- | the typed kind of an element type (section 1): Int, Int64, Float, Float64 are f64; a sized type of the overlay its own kind
kindOf :: Map.Map Module.Name I.Interface -> R.TType -> Maybe String
kindOf ifaces t =
  case R.strip t of
    R.TCon h n []
      | h == ModuleName.basics, T.nameToChars n `elem` ["Int", "Float"] -> Just "f64"
      | Just s <- Sized.sizedOfTypeId (Members.typeId h n), overlaySized s -> Just (JsVector.sizedKind s)
    _ -> Nothing
  where
    overlaySized s =
      case Map.lookup (Module.fromString (S.fromChars (Sized.typeName s))) ifaces of
        Just iface | Just u <- Map.lookup (typeName (Sized.typeName s)) (I._unions iface) -> ctorNames u == [Sized.markerName s]
        _ -> False



-- TRAVERSAL


moduleBodies :: Can.Module -> [Can.Expr]
moduleBodies modul =
  go (Can._decls modul)
  where
    go decls =
      case decls of
        Can.Declare d rest -> defBody d : go rest
        Can.DeclareRec d ds rest -> defBody d : map defBody ds ++ go rest
        Can.SaveTheEnvironment -> []


defBody :: Can.Def -> Can.Expr
defBody def =
  case def of
    Can.Def _ _ body -> body
    Can.TypedDef _ _ _ body _ -> body


anyExpr :: (Can.Expr_ -> Bool) -> Can.Expr -> Bool
anyExpr p (A.At _ expr) =
  p expr || any (anyExpr p) (children expr)


children :: Can.Expr_ -> [Can.Expr]
children expr =
  case expr of
    Can.List es -> es
    Can.Negate e -> [e]
    Can.Binop _ _ _ _ l r -> [l, r]
    Can.Lambda _ e -> [e]
    Can.Call f as -> f : as
    Can.If bs e -> concatMap (\(c, x) -> [c, x]) bs ++ [e]
    Can.Let d e -> [defBody d, e]
    Can.LetRec ds e -> map defBody ds ++ [e]
    Can.LetDestruct _ x e -> [x, e]
    Can.Case e bs -> e : [ b | Can.CaseBranch _ b <- bs ]
    Can.Access e _ -> [e]
    Can.Update _ e fs -> e : [ x | Can.FieldUpdate _ x <- Map.elems fs ]
    Can.Record fs -> Map.elems fs
    Can.Pair a b -> [a, b]
    Can.Triple a b c -> [a, b, c]
    _ -> []


mapDecls :: (Can.Expr -> Can.Expr) -> Can.Decls -> Can.Decls
mapDecls f decls =
  case decls of
    Can.Declare d rest -> Can.Declare (mapDef f d) (mapDecls f rest)
    Can.DeclareRec d ds rest -> Can.DeclareRec (mapDef f d) (map (mapDef f) ds) (mapDecls f rest)
    Can.SaveTheEnvironment -> Can.SaveTheEnvironment


mapDef :: (Can.Expr -> Can.Expr) -> Can.Def -> Can.Def
mapDef f def =
  case def of
    Can.Def n ps body -> Can.Def n ps (f body)
    Can.TypedDef n vs ps body t -> Can.TypedDef n vs ps (f body) t


-- | rewrite every node (the children first; `one` sees the node with its region)
mapExpr :: (A.Region -> Can.Expr_ -> Can.Expr_) -> Can.Expr -> Can.Expr
mapExpr one (A.At region expr) =
  A.At region (one region (descend expr))
  where
    go = mapExpr one
    descend e =
      case e of
        Can.List es -> Can.List (map go es)
        Can.Negate x -> Can.Negate (go x)
        Can.Binop o h n a l r -> Can.Binop o h n a (go l) (go r)
        Can.Lambda ps x -> Can.Lambda ps (go x)
        Can.Call f as -> Can.Call (go f) (map go as)
        Can.If bs x -> Can.If [ (go c, go y) | (c, y) <- bs ] (go x)
        Can.Let d x -> Can.Let (mapDef go d) (go x)
        Can.LetRec ds x -> Can.LetRec (map (mapDef go) ds) (go x)
        Can.LetDestruct p x y -> Can.LetDestruct p (go x) (go y)
        Can.Case x bs -> Can.Case (go x) [ Can.CaseBranch p (go b) | Can.CaseBranch p b <- bs ]
        Can.Access x f -> Can.Access (go x) f
        Can.Update n x fs -> Can.Update n (go x) (Map.map (\(Can.FieldUpdate r y) -> Can.FieldUpdate r (go y)) fs)
        Can.Record fs -> Can.Record (Map.map go fs)
        Can.Pair a b -> Can.Pair (go a) (go b)
        Can.Triple a b c -> Can.Triple (go a) (go b) (go c)
        _ -> e


fromChars :: String -> N.Name
fromChars =
  N.fromString . S.fromChars


typeName :: String -> T.Name
typeName =
  T.nameFromString . S.fromChars
