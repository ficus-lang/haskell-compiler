-- INTEG-40: elm/json stays in an application. Outline.read refuses an elm.json without it in "direct" or "indirect", and the
-- solver, which starts from the direct and test dependencies, has no reason to keep it when no package of the application needs
-- it (Elm 0.19.3 `install` then drops it or moves it to the test dependencies).
module Firmiana.KeepJson
  ( solution
  )
  where


import qualified Data.Map as Map

import qualified Elm.Package as Pkg
import qualified Elm.Version as V


-- | A solution of the solver, with elm/json at the version it had where no constraint asked for it. `had` are the dependencies,
-- direct and indirect, before the change. elm/json needs only elm/core, which every solution has.
solution :: Map.Map Pkg.Name V.Version -> Map.Map Pkg.Name V.Version -> Map.Map Pkg.Name V.Version
solution had solved =
  case Map.lookup Pkg.json had of
    Just vsn -> Map.insertWith (\_ new -> new) Pkg.json vsn solved
    Nothing  -> solved
