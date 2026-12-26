{-# OPTIONS_GHC -Wall #-}
-- T5-E3: the clones from which a given set of clones can be reached, in one pass over a reverse index of the references.
--
-- `LiftFloat.floatClones` took the union of the set and of every clone with a reference into it, again and again until it did not grow:
-- one look at every reference of the program per step of the longest chain, and a Set.member per reference. A work list over the users
-- of each clone looks at a reference once. The set is the same.
module Firmiana.Mono.Reach
  ( reachBack
  )
  where


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Ir


-- | the seeds, and every clone that refers (directly or through other clones) to one of them; `refs` has the references of each clone
reachBack :: Map.Map CloneId [CloneId] -> Set.Set CloneId -> Set.Set CloneId
reachBack refs seeds = go seeds (Set.toList seeds)
  where
    users = Map.fromListWith (++) [ (r, [c]) | (c, rs) <- Map.toList refs, r <- rs ]
    go seen [] = seen
    go seen (x : queue) =
      let (seen', queue') = List.foldl' visit (seen, queue) (Map.findWithDefault [] x users)
      in go seen' queue'
    visit (seen, queue) u
      | Set.member u seen = (seen, queue)
      | otherwise = (Set.insert u seen, u : queue)
