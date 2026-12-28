{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CteOrphans
  ( withoutOrphans
  )
  where

-- KNOWN-OWN (docs/notes/KNOWN-OWN.md): the lifted clones of a value that Cte replaced by its result. The result refers to none of them, so
-- they are dead; one that captures a variable of the old initialiser has no scope any more (the closedness check of the Known pass
-- refused the whole program for it). It goes, with the clones lifted out of it. In verify mode the copy of the value that keeps the
-- initialiser becomes the owner.

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Captured (refsTo)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir


-- | `caps`: the captured variables before the pass; `replaced`: the values that got their result, with the copy that keeps the initialiser
-- (verify mode); `roots`: the clones that the program holds by other means than a reference
withoutOrphans :: Map.Map CloneId [(String, Class)] -> Map.Map CloneId (Maybe CloneId) -> [CloneId] -> [MDef] -> [MDef]
withoutOrphans caps replaced roots clones
  | null lost = clones
  | otherwise = [ reown d | d <- clones, not (Set.member (mdClone d) gone) ]
  where
    -- the lifted clones that captured a variable of a replaced value
    lost = [ (mdClone d, copy) | d <- clones, Just o <- [mdLifted d], Just copy <- [Map.lookup o replaced], not (null (Map.findWithDefault [] (mdClone d) caps)) ]
    copies = Map.fromList [ (c, copy) | (c, Just copy) <- lost, not (Set.member c held) ]
    reown d = maybe d (\copy -> d { mdLifted = Just copy }) (Map.lookup (mdClone d) copies)
    -- those that a result does refer to (FIRMIANA_CTE_CLOSURES=1) keep their owner
    held = Set.fromList (concat [ maybe [] (refsTo (`Set.member` lostSet)) (mdBody d) | d <- clones, Map.member (mdClone d) replaced ])
    lostSet = Set.fromList (map fst lost)
    owners = Map.fromList [ (mdClone d, o) | d <- clones, Just o <- [mdLifted d] ]
    below n c = Set.member c lostSet || (n > (0 :: Int) && maybe False (below (n - 1)) (Map.lookup c owners))
    candidates = Set.fromList (filter (below 20) (Map.keys owners))
    refs = Map.fromList [ (mdClone d, rs) | d <- clones, rs@(_ : _) <- [maybe [] (refsTo (`Set.member` candidates)) (mdBody d) ++ filter (`Set.member` candidates) (mdNeeds d)] ]
    gone = Set.difference candidates (walk Set.empty (roots ++ concat [ rs | (c, rs) <- Map.toList refs, not (Set.member c candidates) ]))
    walk seen [] = seen
    walk seen (c : cs)
      | Set.member c seen = walk seen cs
      | otherwise = walk (Set.insert c seen) (Map.findWithDefault [] c refs ++ cs)
