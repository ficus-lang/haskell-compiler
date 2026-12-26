-- Firmiana (PERF-big): adding the names of a pattern, a let or a lambda to the variables in scope.
--
-- Elm's `addLocals` merged the new names with the whole map of variables in scope (`Map.mergeA` with `mapMissing` on the
-- scope side), so every let, lambda and case branch rebuilt a map as large as the module's top level (pmarreck 8af45b1e:
-- quadratic canonicalization; N top level functions of 4 scopes each made 6.4 s and 4.5 GB at N = 4000).  Here only the
-- names that are already in scope are examined (the shadowing check) and the new entries are inserted into the old map,
-- so a scope costs O(k log n) for k new names, and the old map's structure is shared.
--
-- The errors are the same, in the same order: the checks of the colliding names run in key order in the applicative of
-- `Result`, as `mergeA`'s `zipWithAMatched` did.
module Canonicalize.Environment.AddLocals
  ( insertLocals
  )
  where


import qualified Data.Map.Strict as Map

import qualified Reporting.Result as Result


-- | `insertLocals new both names vars`: `vars` with every key of `names` set to `new region`, where a key that `vars` has
-- already is decided by `both key region oldValue` (which may fail, or give the new value)
insertLocals
  :: Ord k
  => (r -> v)
  -> (k -> r -> v -> Result.Result i w e v)
  -> Map.Map k r
  -> Map.Map k v
  -> Result.Result i w e (Map.Map k v)
insertLocals new both names vars =
  fmap
    (\collided -> Map.union collided (Map.union (Map.map new names) vars))
    (sequenceA (Map.intersectionWithKey both names vars))
