{-# LANGUAGE BangPatterns #-}
module Canonicalize.Environment.BuiltinList
  ( addListType
  , addQualifiedTypes
  )
  where


-- Ficcus (track E3, fix listamb): the built-in `List` type is reachable as `List.List` / `L.List` through an import of
-- the module `List`. That injected entry is a fallback only: when another import under the same prefix exports a type
-- `List` (e.g. `import Core as List` with `Core exposing (List)`), that type is `List.List`, as in Elm 0.19.3, which
-- has no `List.List` at all. The result does not depend on the order of the imports.


import qualified Data.Map.Strict as Map

import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Canonicalize.Environment as Env
import qualified Elm.ModuleName as ModuleName


-- | Ficcus (track E3; `.fic` only since fix/elm-mode): the type info of an imported module with the built-in `List` added
-- when the module is `List`, so that `List.List` / `L.List` name it. Elm 0.19.3 has no `List.List`, so a `.elm` module
-- (fic False) gets the info unchanged and `List.List` is an unknown type there, as in elm0193.
addListType
  :: Bool
  -> ModuleName.Canonical
  -> Map.Map T.Name (Env.Type, Env.Exposed N.Name Env.Ctor)
  -> Map.Map T.Name (Env.Type, Env.Exposed N.Name Env.Ctor)
addListType fic home rawTypeInfo =
  if fic && home == ModuleName.list
  then Map.insert T.list (Env.Union 1 ModuleName.list, Map.empty) rawTypeInfo
  else rawTypeInfo


addQualifiedTypes
  :: ModuleName.Canonical
  -> Module.Prefix
  -> Env.Exposed T.Name Env.Type
  -> Env.Qualified T.Name Env.Type
  -> Env.Qualified T.Name Env.Type
addQualifiedTypes home prefix types qts =
  let
    !existing = Map.findWithDefault Map.empty prefix qts
    !newHasReal = home /= ModuleName.list && Map.member T.list types
    !oldHasReal = maybe False (not . isInjected) (Map.lookup T.list existing)

    !types2 =
      if home == ModuleName.list && oldHasReal
      then Map.filterWithKey (\k info -> not (k == T.list && isInjected info)) types
      else types

    !existing2 =
      if newHasReal && maybe False isInjected (Map.lookup T.list existing)
      then Map.delete T.list existing
      else existing
  in
  Map.insert prefix (Map.unionWith Env.mergeInfo types2 existing2) qts


isInjected :: Env.Info Env.Type -> Bool
isInjected info =
  case info of
    Env.Specific h (Env.Union _ h2) -> h == ModuleName.list && h2 == ModuleName.list
    _                               -> False
