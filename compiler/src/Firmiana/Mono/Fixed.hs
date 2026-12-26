{-# OPTIONS_GHC -Wall #-}
-- | T5-E2: greatest fixed points that look again only at what can have changed.
--
-- Several passes of the Mono pipeline (the quiet clones of Inline, the calm clones of ListFuse) repeat `Set.filter (keeps s) s` until the
-- set stays, and each round reads every body again. `shrinkTo` gives the same set and reads a body again only when a clone that it
-- refers to has left the set.
module Firmiana.Mono.Fixed
  ( shrinkTo
  )
  where


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set


-- | The greatest set within `start` in which every element is kept by `keeps`, for a `keeps` that can only turn from True to False
-- when elements leave the set (all the uses of the set in the callers are `Set.member`, which gets harder as the set shrinks).
-- That set is unique, so it is the one that repeating the filter reaches. `uses c` are the elements whose leaving can change
-- `keeps _ c`: more than that is harmless, fewer is a mistake.
shrinkTo :: Ord c => (c -> [c]) -> (Set.Set c -> c -> Bool) -> Set.Set c -> Set.Set c
shrinkTo uses keeps start =
  go start (Set.toList start)
  where
    -- who looks at an element, among the elements of the start
    users = Map.fromListWith (++) [ (u, [c]) | c <- Set.toList start, u <- uses c, Set.member u start ]
    go s [] = s
    go s (c : work)
      | not (Set.member c s) = go s work
      | keeps s c = go s work
      | otherwise = go (Set.delete c s) (Map.findWithDefault [] c users ++ work)
