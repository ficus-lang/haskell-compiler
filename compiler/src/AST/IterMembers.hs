{-# OPTIONS_GHC -Wall #-}
-- Ficcus (ITER-d, docs/ITER-DESIGN.md sections 5 and 7.5): `toIter` and `fromIter` as attached functions of the built-in
-- containers List, Array, Vector, Set and Dict. Their definitions are the conversions of the core module `Iter`
-- (overlay/Iter.fic): `toIter` of a List is `Iter.fromList`, `fromIter` is `Iter.toList`, and so on. This module has the
-- facts the canonicalizer (Canonicalize.IterMembers), the solver (Type.Members), the specializer and the error texts
-- share.
module AST.IterMembers
  ( isMember
  , isContainerId
  , conversion
  , annotation
  , containerNames
  , selectorType
  , iterHome
  , isIterTypeId
  )
  where


import qualified Data.Map.Strict as Map

import qualified AST.Canonical as Can
import qualified AST.Prim.Module as Module
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as TV
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified String as S


data Container = CList | CArray | CVector | CSet | CDict


isMember :: String -> Bool
isMember member =
  member == "toIter" || member == "fromIter"


-- the type ids of AST.Members.typeId
containerOf :: String -> Maybe Container
containerOf tid =
  lookup tid
    [ ("elm/core:List.List", CList), ("elm/core:Array.Array", CArray), ("author/project:Vector.Vector", CVector)
    , ("elm/core:Set.Set", CSet), ("elm/core:Dict.Dict", CDict) ]


isContainerId :: String -> Bool
isContainerId tid =
  maybe False (const True) (containerOf tid)


containerNames :: [String]
containerNames =
  [ "List", "Array", "Vector", "Set", "Dict" ]


-- | the function of `Iter` that is the member of the container with this type id
conversion :: String -> String -> Maybe String
conversion tid member
  | not (isMember member) = Nothing
  | otherwise = fmap ((direction ++) . suffix) (containerOf tid)
  where
    direction = if member == "toIter" then "from" else "to"
    suffix c =
      case c of
        CList -> "List"
        CArray -> "Array"
        CVector -> "Vector"
        CSet -> "Set"
        CDict -> "Dict"


-- | the type of the member of the container with this type id: the type of its `conversion`
annotation :: String -> String -> Maybe Can.Annotation
annotation tid member
  | not (isMember member) = Nothing
  | otherwise = fmap make (containerOf tid)
  where
    make c =
      case c of
        CList -> shape ["a"] (core "List" "List" [var "a"]) (list (var "a")) (var "a")
        CArray -> shape ["a"] (core "Array" "Array" [var "a"]) int (var "a")
        CVector -> shape ["a"] (named (inProject "Vector") "Vector" [var "a"]) int (var "a")
        CSet ->
          let e = if member == "toIter" then "a" else "comparable" in
          shape [e] (core "Set" "Set" [var e]) (list (var e)) (var e)
        CDict ->
          let k = if member == "toIter" then "k" else "comparable"
              entry = Can.TPair (var k) (var "v")
          in
          shape [k, "v"] (core "Dict" "Dict" [var k, var "v"]) (list entry) entry

    -- `C -> Iter state element` or `Iter s element -> C` (any state: `Iter.toList` takes every iterator)
    shape free tipe state element =
      if member == "toIter"
        then forall free (Can.TLambda tipe (iter state element))
        else forall ("s" : free) (Can.TLambda (iter (var "s") element) tipe)

    forall free t =
      Can.Forall (Map.fromList [ (typeVar v, ()) | v <- free ]) t

    list x = core "List" "List" [x]
    int = core "Basics" "Int" []


-- | the type of the selector (the bare name `toIter` or `fromIter`) with the subject variable `a`:
-- `a -> Iter b c` and `Iter b c -> a`
selectorType :: String -> Can.Type
selectorType member
  | member == "toIter" = Can.TLambda (var "a") it
  | otherwise = Can.TLambda it (var "a")
  where
    it = iter (var "b") (var "c")


-- | the core module `Iter` of an application (the overlay)
iterHome :: ModuleName.Canonical
iterHome =
  inProject "Iter"


isIterTypeId :: String -> Bool
isIterTypeId tid =
  tid == "author/project:Iter.Iter"


iter :: Can.Type -> Can.Type -> Can.Type
iter state element =
  named iterHome "Iter" [state, element]


inProject :: String -> ModuleName.Canonical
inProject m =
  ModuleName.Canonical Pkg.dummyName (Module.fromString (S.fromChars m))


core :: String -> String -> [Can.Type] -> Can.Type
core m =
  named (ModuleName.Canonical Pkg.core (Module.fromString (S.fromChars m)))


named :: ModuleName.Canonical -> String -> [Can.Type] -> Can.Type
named home name =
  Can.TType home (T.nameFromString (S.fromChars name))


typeVar :: String -> TV.Var
typeVar =
  TV.varFromString . S.fromChars


var :: String -> Can.Type
var =
  Can.TVar . typeVar
