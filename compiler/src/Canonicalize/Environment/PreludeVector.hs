{-# LANGUAGE BangPatterns, PatternGuards #-}
module Canonicalize.Environment.PreludeVector
  ( addSoftImport
  , isSoft
  , withoutSoft
  , addVectorType
  )
  where


-- Ficcus (PRELUDE-1, packages request 17): a `.fic` module sees the built-in type `Vector` without `import Vector exposing (Vector)`,
-- as if the prelude had that import. The import is soft: the parser adds it (addSoftImport, only to a `.fic` module whose text
-- mentions `Vector`, so that a program that never says the word compiles exactly as before) with the zero region that no import in the
-- source has, and createInitialEnv applies it last (addVectorType), only when
--   * the interface of the module `Vector` is the built-in one (its type has the constructor `FicVectorBuiltin`; a module `Vector` of
--     the project or of a package wins), and
--   * no import already exposes a type `Vector` (an explicit `import X exposing (Vector)` takes precedence; a local type `Vector`
--     takes precedence in Canonicalize.Environment.Local, which overwrites foreign types).
-- `.elm` modules never get it (they follow Elm 0.19.3).


import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.Map.Strict as Map

import qualified AST.Canonical as Can
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Source as Src
import qualified Canonicalize.Environment as Env
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Reporting.Annotation as A
import qualified String as S


vectorModule :: Module.Name
vectorModule = Module.fromString (S.fromChars "Vector")


vectorType :: T.Name
vectorType = T.nameFromString (S.fromChars "Vector")


marker :: N.Name
marker = N.fromString (S.fromChars "FicVectorBuiltin")


-- | the soft import is added when the source text mentions `Vector` and the module is not itself `Vector`
addSoftImport :: B.ByteString -> Src.Module -> Src.Module
addSoftImport source modul@(Src.Module name exports docs imports values unions aliases binops effects) =
  if isVectorModule name || not (BC.pack "Vector" `B.isInfixOf` source)
  then modul
  else Src.Module name exports docs (imports ++ [soft]) values unions aliases binops effects
  where
    isVectorModule (Just (A.At _ n)) = n == vectorModule
    isVectorModule Nothing = False


soft :: Src.Import
soft =
  Src.Import (A.At A.zero vectorModule) Nothing (Src.Explicit [ Src.Upper (A.At A.zero vectorType) Src.Private ])


isSoft :: Src.Import -> Bool
isSoft (Src.Import (A.At region name) _ _) =
  region == A.zero && name == vectorModule


withoutSoft :: [Src.Import] -> [Src.Import]
withoutSoft = filter (not . isSoft)


-- | the types exposed after the imports, the interfaces of the dependencies: the types with the built-in `Vector` added when the rule holds
addVectorType
  :: Map.Map Module.Name I.Interface
  -> Env.Exposed T.Name Env.Type
  -> Env.Exposed T.Name Env.Type
addVectorType ifaces ts =
  case Map.lookup vectorModule ifaces of
    Just (I.Interface pkg _ unions _ _)
      | not (Map.member vectorType ts)
      , Just union <- Map.lookup vectorType unions
      , isBuiltin (I.extractUnion union) ->
          Map.insert vectorType (Env.Specific home (Env.Union 1 home)) ts
      where home = ModuleName.Canonical pkg vectorModule
    _ -> ts


isBuiltin :: Can.Union -> Bool
isBuiltin (Can.Union _ ctors _ _) =
  any (\(Can.Ctor n _ _ _) -> n == marker) ctors
