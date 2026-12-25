{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.KnownCaps
  ( Lineage
  , Pick
  , canonOf
  , copyLineage
  , extrasOf
  , extrasFor
  , knownCapsOn
  , liftCaptures
  )
  where


-- Ficus KNOWN-CLO (docs/notes/KNOWN-CLO.md): what the Known pass does with a known closure that captures variables.
--
-- Known puts the lifted function of a closure in place of a function parameter, so a call through the closure becomes a direct call and
-- its captured variables travel as extra parameters. Two things were lost on the way:
--
--   vclo i f = if i <= 0 then f 0 else let w = Vector.set (i - 1) i (f i) in vclo (i - 1) (\_ -> w)
--
-- 1. The loop. The copy of `vclo` for the closure `\_ -> w` holds a copy of that closure, which was a new known function, so the copy
--    called another copy, 32 times (the budget), and then the original with a closure object. LINEAGE: a lifted clone that is copied by
--    renaming alone does the same as the clone it was copied from, up to the names of its captured variables. A specialization is
--    also found under that clone, and the copy calls itself.
--
-- 2. The hand-over. A lifted function borrows its captured variables (a closure object can be called again), so `f i` gave `w` one more
--    count, `Vector.set` copied it, and `w` was dropped after the recursive call, which was then no tail call. The call of a closure
--    object that nobody else holds hands the captured values over (S6, S7). LIFTED CAPTURES: a direct call that Known made is a call of
--    a version of the function with its captured variables as parameters, for which the borrow inference finds what is consumed.
--    Only for a function that may consume a captured value; one that only looks at them stays as it was.
--
-- FICUS_NO_KNOWN_CAPS=1 turns both off.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Ficus.Mono.Borrow (ownCtx, ownedVars)
import Ficus.Mono.Class
import Ficus.Mono.Free (captures, refClass, usedAndBound)
import Ficus.Mono.Ir


{-# NOINLINE knownCapsOn #-}
knownCapsOn :: Bool
knownCapsOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_KNOWN_CAPS"))


-- LINEAGE


-- | a copy made by renaming alone -> the clone it does the same as, and the name here of each captured variable there
type Lineage = Map.Map CloneId (CloneId, Map.Map String String)


canonOf :: Lineage -> CloneId -> CloneId
canonOf m c = maybe c fst (Map.lookup c m)


-- the name in `c` of a captured variable of the clone it descends from
nameIn :: Lineage -> CloneId -> String -> String
nameIn m c n = maybe n (Map.findWithDefault n n . snd) (Map.lookup c m)


-- | a family was copied: `replaced` are the parameters that got an atom, `rename` the new name of a variable (a captured one of the root
-- keeps its name). A member that captures a replaced parameter is another function and starts a lineage of its own.
copyLineage :: Map.Map CloneId [(String, Class)] -> Set.Set String -> (String -> String) -> [(CloneId, CloneId)] -> Lineage -> Lineage
copyLineage caps replaced rename copies m0 = List.foldl' add m0 copies
  where
    add m (old, new)
      | any (`Set.member` replaced) names = m
      | otherwise = Map.insert new (canonOf m0 old, Map.map rename known) m
      where
        names = map fst (Map.findWithDefault [] old caps)
        known = maybe (Map.fromList [ (n, n) | n <- names ]) snd (Map.lookup old m0)


-- | the closures of a specialization, by argument
type Pick = Maybe CloneId


-- | the extra parameters of a new specialization as its later users need them: per parameter its class and which captured variables (of
-- which argument, by the names of the lineage's first clone) it stands for. `extras`: the parameters, by the names of these closures
extrasOf :: Lineage -> Map.Map CloneId [(String, Class)] -> [Pick] -> [(String, Class)] -> [(Class, [(Int, String)])]
extrasOf m caps picks extras =
  [ (cls, [ (i, first l n) | (i, Just l) <- zip [0 ..] picks, n `elem` map fst (Map.findWithDefault [] l caps) ]) | (n, cls) <- extras ]
  where
    first l n = case Map.lookup l m of
      Just (_, names) | (k : _) <- [ k | (k, v) <- Map.toList names, v == n ] -> k
      _ -> n


-- | the arguments for those parameters in a call with other closures of the same lineage; Nothing when these do not capture the variables
-- that the parameters stand for, or two that must be one
extrasFor :: Lineage -> Map.Map CloneId [(String, Class)] -> [Pick] -> [(Class, [(Int, String)])] -> Maybe [(String, Class)]
extrasFor m caps picks = mapM one
  where
    closures = Map.fromList [ (i, l) | (i, Just l) <- zip [0 :: Int ..] picks ]
    one (cls, uses) =
      case mapM actual uses of
        Just ns@(n : _) | all (== n) ns -> Just (n, cls)
        _ -> Nothing
      where
        actual (i, k) = do
          l <- Map.lookup i closures
          let n = nameIn m l k
          if lookup n (Map.findWithDefault [] l caps) == Just cls then Just n else Nothing


-- LIFTED CAPTURES


-- | the program with the direct calls of the closures `known` turned into calls of versions that take the captured variables as parameters,
-- and the number of versions. `familyOf`: the lifted clones that belong to a clone; `rebuild`: maps the children of an expression
liftCaptures :: ((MExpr -> MExpr) -> MExpr -> MExpr) -> (Map.Map CloneId MDef -> CloneId -> [MDef]) -> Set.Set CloneId -> [MDef] -> ([MDef], Int)
liftCaptures rebuild familyOf known clones
  | Map.null versions = (clones, 0)
  | otherwise = (filter used (concatMap place clones), Map.size versions)
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    caps = captures clones
    ctx = ownCtx Set.empty caps clones
    called = Set.fromList [ l | d <- clones, Just b <- [mdBody d], l <- directCalls b, Set.member l known ]
    chosen = [ (d, familyOf byId (mdClone d)) | l <- Set.toList called, Just d <- [Map.lookup l byId], suits d ]
    suits d
      | Just b <- mdBody d, mdKind d == Function, mdLifted d /= Nothing =
          let held = Map.findWithDefault [] (mdClone d) caps
              eaten = ownedVars ctx b
              bound = Set.unions [ boundIn x | x <- d : familyOf byId (mdClone d) ]
          in any (\(n, c) -> refClass c && Set.member n eaten) held && not (any (\(n, _) -> Set.member n bound) held)
      | otherwise = False
    boundIn x = Set.union (Set.fromList (map fst (mdParams x))) (maybe Set.empty (snd . usedAndBound) (mdBody x))
    firstId = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
    -- the version comes first, then the copies of the lifted clones of its family (they capture its variables by the same names)
    numbered = snd (List.mapAccumL (\k (d, fam) -> (k + 1 + length fam, (d, fam, k))) firstId chosen)
    versions = Map.fromList [ (mdClone d, CloneId k) | (d, _, k) <- numbered ]
    made = Map.fromList [ (mdClone d, version d fam k) | (d, fam, k) <- numbered ]
    version d fam k =
      let ids = Map.fromList (zip (map mdClone fam) (map CloneId [k + 1 ..]))
          owner o = if o == mdClone d then CloneId k else Map.findWithDefault o o ids
          copy x = x { mdBody = fmap (remap ids . redirect) (mdBody x), mdOwn = [], mdTwin = Nothing, mdCapsOwned = False, mdInit = Nothing, mdNeeds = [] }
      in (copy d) { mdClone = CloneId k, mdParams = Map.findWithDefault [] (mdClone d) caps ++ mdParams d, mdLifted = Nothing }
         : [ (copy x) { mdClone = Map.findWithDefault (mdClone x) (mdClone x) ids, mdLifted = fmap owner (mdLifted x) } | x <- fam ]
    place d = Map.findWithDefault [] (mdClone d) made ++ [ d { mdBody = fmap redirect (mdBody d) } ]
    -- a closure (or a member of its family) that no call and no closure object refers to any more is removed
    spare = Set.fromList (concat [ mdClone d : map mdClone fam | (d, fam, _) <- numbered ] ++ map mdClone (concat (Map.elems made)))
    used d = not (Set.member (mdClone d) spare) || Set.member (mdClone d) reached
    placed = concatMap place clones
    refsIn = Map.fromList [ (mdClone d, maybe [] exprRefs (mdBody d) ++ mdNeeds d) | d <- placed ]
    reached = walk Set.empty (concat [ Map.findWithDefault [] (mdClone d) refsIn | d <- placed, not (Set.member (mdClone d) spare) ])
    walk seen [] = seen
    walk seen (c : cs)
      | Set.member c seen = walk seen cs
      | Set.member c spare = walk (Set.insert c seen) (Map.findWithDefault [] c refsIn ++ cs)
      | otherwise = walk (Set.insert c seen) cs
    remap ids e =
      case mNode e of
        MGlobal c | Just c' <- Map.lookup c ids -> e { mNode = MGlobal c' }
        _ -> rebuild (remap ids) e
    redirect e =
      case mNode e of
        MCall h as | MGlobal l <- mNode h, Just v <- Map.lookup l versions, full l as ->
          e { mNode = MCall h { mNode = MGlobal v } ([ MExpr c (MLocal n) | (n, c) <- Map.findWithDefault [] l caps ] ++ map redirect as) }
        _ -> rebuild redirect e
    full l as = fmap (length . mdParams) (Map.lookup l byId) == Just (length as)
    directCalls e =
      (case mNode e of
         MCall h as | MGlobal l <- mNode h, full l as -> [l]
         _ -> [])
      ++ concatMap directCalls (children e)
