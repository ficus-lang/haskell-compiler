{-# OPTIONS_GHC -Wall #-}
-- T5-E3: the captured variables of the clones (Firmiana.Mono.Free.captures) kept up to date as clones change, for the Known pass.
--
-- Known asked `captures` of the whole program after every reduction of an Iter case, after every round of K3 and at the start of each
-- round (about 20 000 times in a compile of a program that uses Iter). A reduction changes the bodies of a few clones, and a clone's
-- captured variables depend only on its own body and on the clones it refers to, so only a changed clone and the clones that refer to it
-- (directly or not) can have another set.
--
-- The table is kept as before (`Map CloneId [(String, Class)]`). Next to it Known keeps an index: for each clone what it refers to
-- and who refers to it, what it uses and binds (read on demand, dropped when the clone changes), and the set of clones that changed
-- since the table was last made right. `syncCaps` makes it right again: it takes the clones that changed and all that refer to them
-- (the region), starts each at what its own body gives and grows the sets to the least fixed point, reading the clones outside the
-- region as they are in the table (their inputs have not changed). The result equals `captures` of the current clones (the check mode
-- of Known, FIRMIANA_CAPS_CHECK=1, compares them at every sync).
module Firmiana.Mono.CapsInc
  ( CapsIdx
  , capsIdx
  , markChanged
  , syncCaps
  , capsEqual
  )
  where


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Free (usedAndBound)
import Firmiana.Mono.Ir


-- | what is known about the clones as they were when the table was last right
data CapsIdx = CapsIdx
  { ciRefs :: Map.Map CloneId [CloneId]                              -- what a clone refers to (not itself), in the order of its body
  , ciUsers :: Map.Map CloneId (Set.Set CloneId)                     -- who refers to a clone (not itself)
  , ciLoc :: Map.Map CloneId (Map.Map String Class, Set.Set String)  -- used variables not bound by the clone, and the variables it binds (parameters too)
  , ciChanged :: Set.Set CloneId                                     -- clones whose definition changed since the table was right
  }


-- | the index of the clones as they are now
capsIdx :: [MDef] -> CapsIdx
capsIdx clones = CapsIdx refs (usersOf refs) Map.empty Set.empty
  where
    refs = Map.fromList [ (mdClone d, refsOfDef d) | d <- clones ]


refsOfDef :: MDef -> [CloneId]
refsOfDef d = [ r | r <- maybe [] exprRefs (mdBody d), r /= mdClone d ]


usersOf :: Map.Map CloneId [CloneId] -> Map.Map CloneId (Set.Set CloneId)
usersOf refs = Map.fromListWith Set.union [ (r, Set.singleton c) | (c, rs) <- Map.toList refs, r <- rs ]


-- | these clones were put in place, changed or removed
markChanged :: [CloneId] -> CapsIdx -> CapsIdx
markChanged cs ix = ix { ciChanged = List.foldl' (flip Set.insert) (ciChanged ix) cs }


-- | the table for the current clones (`defs`), from the table `old` that was right before the clones in the index's changed set changed
syncCaps :: Map.Map CloneId MDef -> CapsIdx -> Map.Map CloneId [(String, Class)] -> (Map.Map CloneId [(String, Class)], CapsIdx)
syncCaps defs ix old
  | Set.null (ciChanged ix) = (old, ix)
  | otherwise = (table, ix' { ciLoc = loc', ciChanged = Set.empty })
  where
    changed = Set.toList (ciChanged ix)
    -- 1. the references of the changed clones, and the users that follow from them
    newRefs = [ (c, maybe [] refsOfDef (Map.lookup c defs)) | c <- changed ]
    ix' = List.foldl' setRefs ix newRefs
    setRefs i (c, rs) =
      let oldRs = Map.findWithDefault [] c (ciRefs i)
          dropped = List.foldl' (dropUser c) (ciUsers i) oldRs
          added = List.foldl' (\u r -> Map.insertWith Set.union r (Set.singleton c) u) dropped rs
      in i { ciRefs = if Map.member c defs then Map.insert c rs (ciRefs i) else Map.delete c (ciRefs i), ciUsers = added }
    dropUser c u r =
      case Map.lookup r u of
        Nothing -> u
        Just s -> let s' = Set.delete c s in if Set.null s' then Map.delete r u else Map.insert r s' u
    users = ciUsers ix'
    refs = ciRefs ix'
    -- 2. the region: the changed clones and everything that refers to them
    region = grow (Set.fromList changed) changed
    grow seen [] = seen
    grow seen (c : rest) =
      let new = [ u | u <- Set.toList (Map.findWithDefault Set.empty c users), not (Set.member u seen) ]
      in grow (List.foldl' (flip Set.insert) seen new) (new ++ rest)
    live = [ c | c <- Set.toList region, Map.member c defs ]
    -- 3. what the bodies of the clones of the region use and bind (the others' are in the index when they have been needed)
    loc0 = List.foldl' (flip Map.delete) (ciLoc ix') changed
    locOf m c = case Map.lookup c m of
      Just l -> (l, m)
      Nothing ->
        let l = case Map.lookup c defs of
              Nothing -> (Map.empty, Set.empty)
              Just d ->
                let (used, bound) = maybe (Map.empty, Set.empty) usedAndBound (mdBody d)
                    own = Set.union bound (Set.fromList (map fst (mdParams d)))
                in (Map.filterWithKey (\k _ -> not (Set.member k own)) used, own)
        in (l, Map.insert c l m)
    -- the first sets: a lifted clone has what its body uses and does not bind, another none
    (start, loc') = List.foldl' first (Map.empty, loc0) live
    first (acc, m) c =
      let lifted = maybe False (\d -> mdLifted d /= Nothing) (Map.lookup c defs)
      in if lifted
           then let (l, m') = locOf m c in (Map.insert c (fst l) acc, m')
           else (Map.insert c Map.empty acc, m)
    -- 4. the sets grow until nothing changes (a clone is looked at again when a clone it refers to has grown)
    result = iter start (Set.fromList live) loc'
    iter cur todo m
      | Set.null todo = (cur, m)
      | otherwise =
          let (cur', m', grew) = List.foldl' step (cur, m, []) (Set.toList todo)
              next = Set.fromList [ u | g <- grew, u <- Set.toList (Map.findWithDefault Set.empty g users), Map.member u cur' ]
          in iter cur' next m'
    step (cur, m, grew) c =
      case [ x | r <- Map.findWithDefault [] c refs, Just x <- [valueOf cur r], not (Map.null x) ] of
        [] -> (cur, m, grew)
        callees ->
          let (l, m') = locOf m c
              own = snd l
              have = Map.findWithDefault Map.empty c cur
              new = Map.union have (Map.unions [ Map.filterWithKey (\k _ -> not (Set.member k own)) x | x <- callees ])
          in if Map.size new == Map.size have then (cur, m', grew) else (Map.insert c new cur, m', c : grew)
    valueOf cur r = case Map.lookup r cur of
      Just x -> Just x
      Nothing -> if Map.member r defs then Just (Map.fromList (Map.findWithDefault [] r old)) else Nothing
    -- 5. the table: the clones that are gone dropped, the region's sets in
    final = fst result
    table = Map.union (Map.map Map.toList final)
                      (List.foldl' (flip Map.delete) old [ c | c <- changed, not (Map.member c defs) ])


-- | do two tables give every clone the same captured variables (an absent clone has none)?
capsEqual :: Map.Map CloneId [(String, Class)] -> Map.Map CloneId [(String, Class)] -> Bool
capsEqual a b = all same (Map.keys (Map.union a b))
  where same c = Map.findWithDefault [] c a == Map.findWithDefault [] c b
