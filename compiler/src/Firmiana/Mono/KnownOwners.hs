{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.KnownOwners
  ( settleOwners
  )
  where

-- KNOWN-OWN (docs/notes/KNOWN-OWN.md): a pass before Known can move or replace the body of a clone and leave its lambdas with an owner
-- that does not bind their captured variables any more. The closedness check at the end of Known then refused the whole program, which was right
-- all the time. Before Known starts, such a lifted clone
--   * that something refers to belongs to the clone that refers to it and binds the variables (BrowserProgram moves an argument of `main`,
--     `view = page picture`, into the function `view` of the program);
--   * that nothing reaches is dropped, with the dead clones lifted out of it (Cte writes the result of a value in place of its body).
-- Every other clone stays as it is, also a dead one whose owner still binds what it captures.

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Captured (refsTo, usedAndBound)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir


-- | the clones with right owners, and `caps` (the captured variables of the clones) for them; `roots`: the clones that the program holds by
-- other means than a reference
settleOwners :: Map.Map CloneId [(String, Class)] -> [CloneId] -> [MDef] -> ([MDef], Map.Map CloneId [(String, Class)])
settleOwners caps roots clones
  | Map.null lost = (clones, caps)
  | otherwise = ( [ d { mdLifted = fmap (\o -> Map.findWithDefault o (mdClone d) moved) (mdLifted d) } | d <- clones, not (Set.member (mdClone d) gone) ]
                , Map.filterWithKey (\c _ -> not (Set.member c gone)) caps )
  where
    names c = map fst (Map.findWithDefault [] c caps)
    -- the lifted clones that capture something, with their owners
    capturing = Map.fromList [ (mdClone d, o) | d <- clones, Just o <- [mdLifted d], not (null (names (mdClone d))) ]
    owners = Set.fromList (Map.elems capturing)
    scopes = Map.fromList [ (mdClone d, scope d) | d <- clones, Set.member (mdClone d) owners ]
    -- as in Known.checkClosed
    scope d = Set.unions [ Set.fromList (map fst (mdParams d)), maybe Set.empty (snd . usedAndBound) (mdBody d), Set.fromList (names (mdClone d)) ]
    binds s c = all (`Set.member` s) (names c)
    lost = Map.filterWithKey (\c o -> maybe False (\s -> not (binds s c)) (Map.lookup o scopes)) capturing

    -- from here on only when there is one
    refs = Map.fromList [ (mdClone d, rs) | d <- clones, rs@(_ : _) <- [maybe [] (refsTo (`Map.member` capturing)) (mdBody d) ++ filter (`Map.member` capturing) (mdNeeds d)] ]
    reached = walk Set.empty (filter (`Map.member` capturing) roots ++ concat [ rs | (c, rs) <- Map.toList refs, not (Map.member c capturing) ])
    walk seen [] = seen
    walk seen (c : cs)
      | Set.member c seen = walk seen cs
      | otherwise = walk (Set.insert c seen) (Map.findWithDefault [] c refs ++ cs)
    moved = Map.fromListWith (\_ first -> first)
              [ (c, mdClone d) | d <- clones, c <- Map.findWithDefault [] (mdClone d) refs, Map.member c lost, Set.member c reached, c /= mdClone d, binds (scope d) c ]
    dead = Map.filterWithKey (\c _ -> not (Set.member c reached)) capturing
    taken = below (Set.fromList [ c | c <- Map.keys lost, Map.member c dead ])
    below s =
      let s' = Set.union s (Map.keysSet (Map.filter (`Set.member` s) dead))
      in if Set.size s' == Set.size s then s else below s'
    -- one that a dead clone refers to stays with it when that one stays
    gone = Set.difference taken (walk Set.empty (concat [ Map.findWithDefault [] c refs | c <- Map.keys dead, not (Set.member c taken) ]))
