{-# OPTIONS_GHC -Wall #-}
-- T5-E3: the captured variables of a few clones, from the clones they can reach only.
--
-- `Free.captures` of all the clones of a program is what a pass needs when it asks for many of them; ListFuse asks for the
-- arguments of three clones (`List.sum`, `List.product`, `List.length`: is the function they fold with closed?). The captured
-- variables of a clone depend only on the clones reachable from it, so the table of those clones holds the same sets for the roots.
module Firmiana.Mono.CapsOf
  ( capturesOf
  )
  where


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Free (captures)
import Firmiana.Mono.Ir


-- | `captures` for the clones reachable from the roots (the roots included): the same entry for each of them as in `captures clones`
capturesOf :: [MDef] -> [CloneId] -> Map.Map CloneId [(String, Class)]
capturesOf clones roots = captures [ d | d <- clones, Set.member (mdClone d) reached ]
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    reached = walk Set.empty roots
    walk seen [] = seen
    walk seen (c : rest)
      | Set.member c seen = walk seen rest
      | otherwise =
          case Map.lookup c byId of
            Nothing -> walk seen rest
            Just d -> walk (Set.insert c seen) (maybe [] exprRefs (mdBody d) ++ rest)
