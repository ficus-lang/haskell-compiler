{-# OPTIONS_GHC -Wall #-}
-- Ficcus (ITER-d, docs/ITER-DESIGN.md section 7.5): the names `toIter` and `fromIter` in a module that has the core module
-- `Iter` in its environment (an `import Iter`, or the import behind `..`); every other module is as before.
--
--   * qualified, `List.fromIter` (also through an import alias of the container's module): the very `Iter.toList`, so
--     fusion and the vector rewrites see the same call as a written one;
--   * bare, `toIter` / `fromIter`: a selector (AST.Selectors), whose subject picks a built-in container or a custom type
--     with the member (G70). `fromIter` is picked by the result type.
module Canonicalize.IterMembers
  ( alias
  , hasIter
  )
  where


import qualified Data.Map.Strict as Map

import qualified AST.Canonical as Can
import qualified AST.IterMembers as IterMembers
import qualified AST.Members as Members
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Canonicalize.Environment as Env
import qualified Elm.ModuleName as ModuleName
import qualified String as S


-- the values of the core `Iter`, under whichever prefix it was imported (a project or package module `Iter` has no marker)
iterValues :: Env.Qualified N.Name Can.Annotation -> Maybe (Map.Map N.Name (Env.Info Can.Annotation))
iterValues qvs =
  case filter isCore (Map.elems qvs) of
    values : _ -> Just values
    [] -> Nothing
  where
    isCore values =
      case Map.lookup (name "ficIterOverlay") values of
        Just (Env.Specific home _) -> home == IterMembers.iterHome
        _ -> False


hasIter :: Env.Env -> Bool
hasIter (Env.Env _ _ _ _ _ qvs _ _) =
  maybe False (const True) (iterValues qvs)


-- | `Prefix.toIter` / `Prefix.fromIter` where `Prefix` is a built-in container's module that has no value of that name
alias :: Env.Env -> Module.Prefix -> N.Name -> Maybe Can.Expr_
alias (Env.Env _ _ _ _ _ qvs _ _) prefix member
  | not (IterMembers.isMember (N.toChars member)) = Nothing
  | otherwise =
      do  values <- Map.lookup prefix qvs
          if Map.member member values then Nothing else Just ()
          home <- homeOf values
          function <- IterMembers.conversion (containerId home) (N.toChars member)
          iter <- iterValues qvs
          case Map.lookup (name function) iter of
            Just (Env.Specific iterHome annotation) -> Just (Can.VarForeign iterHome (name function) annotation)
            _ -> Nothing
  where
    -- the module behind the prefix, by a function that all five containers have
    homeOf values =
      case Map.lookup (name "foldl") values of
        Just (Env.Specific home _) -> Just home
        _ -> Nothing

    -- the type of a container is named as its module
    containerId home@(ModuleName.Canonical _ m) =
      Members.typeId home (T.nameFromString (S.fromChars (Module.toChars m)))


name :: String -> N.Name
name =
  N.fromString . S.fromChars
