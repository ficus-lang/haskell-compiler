{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.KnownCaps
  ( Lineage
  , Pick
  , canonOf
  , copyLineage
  , extrasOf
  , extrasFor
  , knownCapsOn
  , liftCaptures
  , liftTwinCaptures
  , mapChildrenM
  )
  where


-- Firmiana KNOWN-CLO (docs/notes/KNOWN-CLO.md): what the Known pass does with a known closure that captures variables.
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
--    Only for a function that may consume a captured value, and only where its caller can give one up: the caller owns it (its parameter,
--    a let or a pattern variable) and does not use it again. Every other call stays as it was. The caller's own captured variables
--    are borrowed, except in its twin (Firmiana.Mono.Twin), the copy that is entered when nobody else holds the closure object: Twin asks
--    for the same change in the bodies of the twins (`liftTwinCaptures`), so the ordinary entry of a closure stays as it was too.
--
-- FIRMIANA_NO_KNOWN_CAPS=1 turns both off.


import Control.Monad.State.Strict (evalState, get, put)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Borrow (ownCtx, ownedVars)
import Firmiana.Mono.Class
import Firmiana.Mono.Captured (refsTo)
import Firmiana.Mono.Free (captures, patVars, refClass, usedAndBound)
import Firmiana.Mono.Ir


{-# NOINLINE knownCapsOn #-}
knownCapsOn :: Bool
knownCapsOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_KNOWN_CAPS"))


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


-- | the clones with the direct calls of the closures `known` turned into calls of versions that take the captured variables as parameters
-- (where the caller can give one up), and the number of versions. `familyOf`: the lifted clones that belong to a clone; a version gets a
-- copy of them, so that a later pass can rename its variables
liftCaptures :: (Map.Map CloneId MDef -> CloneId -> [MDef]) -> Set.Set CloneId -> [MDef] -> ([MDef], Int)
liftCaptures familyOf known clones = lift False familyOf (`Set.member` known) clones


-- | the same in the bodies of the twins, for every lifted function they call. The versions share the lifted clones of the original (they
-- find the captured variables by the same names; nothing renames them after this)
liftTwinCaptures :: [MDef] -> [MDef]
liftTwinCaptures clones
  | knownCapsOn = fst (lift True (\_ _ -> []) (const True) clones)
  | otherwise = clones


lift :: Bool -> (Map.Map CloneId MDef -> CloneId -> [MDef]) -> (CloneId -> Bool) -> [MDef] -> ([MDef], Int)
lift inTwins familyOf known clones
  | Map.null versions || Set.null usedVersions = (clones, 0)
  | otherwise = (filter used placed, Set.size usedVersions)
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    caps = captures clones
    ctx = ownCtx Set.empty caps clones
    hosts d = not inTwins || mdCapsOwned d
    -- what a host cannot give up
    lent d = if mdCapsOwned d then Set.empty else Set.fromList (map fst (held d))
    held d = Map.findWithDefault [] (mdClone d) caps
    -- the lifted functions with captured references that are called directly, and which of these each may consume, itself or through
    -- another of them
    candidates = Map.fromList [ (l, d) | l <- Set.toList (Set.fromList (concat (Map.elems direct))), Just d <- [Map.lookup l liftable], unbound d ]
    calls = Map.map (filter (`Map.member` candidates) . directIn) candidates
    -- CS-9: which of these functions a clone calls directly, found once
    liftable = Map.fromList [ (mdClone d, d) | d <- clones, mdKind d == Function, mdLifted d /= Nothing, not (mdCapsOwned d), known (mdClone d), any (refClass . snd) (held d) ]
    direct = Map.fromList [ (mdClone d, ls) | d <- clones, Just b <- [mdBody d], ls@(_ : _) <- [directCalls [] b] ]
    directIn d = Map.findWithDefault [] (mdClone d) direct
    refsHeld d = Set.fromList [ n | (n, c) <- held d, refClass c ]
    eaten = grow (Map.map (\d -> maybe Set.empty (Set.intersection (refsHeld d) . ownedVars ctx) (mdBody d)) candidates)
    grow m =
      let m' = Map.mapWithKey (\l d -> Set.union (m Map.! l) (Set.intersection (refsHeld d) (Set.unions [ m Map.! c | c <- calls Map.! l ]))) candidates
      in if m' == m then m else grow m'
    unbound d = let bound = Set.unions [ boundIn x | x <- d : familyOf byId (mdClone d) ] in not (any (\(n, _) -> Set.member n bound) (held d))
    boundIn x = Set.union (Set.fromList (map fst (mdParams x))) (maybe Set.empty (snd . usedAndBound) (mdBody x))
    gives = Map.filter (not . Set.null) eaten
    chosen = [ (d, familyOf byId l) | (l, d) <- Map.toList candidates, Map.member l gives ]
    firstId = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
    -- the version comes first, then the copies of the lifted clones of its family (they capture its variables by the same names)
    numbered = snd (List.mapAccumL (\k (d, fam) -> (k + 1 + length fam, (d, fam, k))) firstId chosen)
    versions = Map.fromList [ (mdClone d, CloneId k) | (d, _, k) <- numbered ]
    made = Map.fromList [ (mdClone d, version d fam k) | (d, fam, k) <- numbered ]
    version d fam k =
      let ids = Map.fromList (zip (map mdClone fam) (map CloneId [k + 1 ..]))
          owner o = if o == mdClone d then CloneId k else Map.findWithDefault o o ids
          copy x mine = x { mdBody = fmap (remap ids . redirect mine Set.empty) (mdBody x), mdOwn = [], mdTwin = Nothing, mdCapsOwned = False, mdInit = Nothing, mdNeeds = [] }
      in (copy d Set.empty) { mdClone = CloneId k, mdParams = held d ++ mdParams d, mdLifted = Nothing }
         : [ (copy x (lent x)) { mdClone = Map.findWithDefault (mdClone x) (mdClone x) ids, mdLifted = fmap owner (mdLifted x) } | x <- fam ]
    place d = Map.findWithDefault [] (mdClone d) made ++ [ if hosts d && any (`Map.member` versions) (directIn d)
                                                            then d { mdBody = fmap (redirect (lent d) Set.empty) (mdBody d) } else d ]
    -- a version that no call uses is removed, and in Known also a closure (or a member of its family) that nothing refers to any more
    spare = Set.fromList ((if inTwins then [] else concat [ mdClone d : map mdClone fam | (d, fam, _) <- numbered ]) ++ map mdClone (concat (Map.elems made)))
    used d = not (Set.member (mdClone d) spare) || Set.member (mdClone d) reached
    usedVersions = Set.filter (`Set.member` reached) (Set.fromList (Map.elems versions))
    placed = concatMap place clones
    -- only the references to them matter
    refsIn = Map.fromList [ (mdClone d, rs) | d <- placed, rs@(_ : _) <- [maybe [] (refsTo (`Set.member` spare)) (mdBody d) ++ filter (`Set.member` spare) (mdNeeds d)] ]
    reached = walk Set.empty (concat [ rs | (c, rs) <- Map.toList refsIn, not (Set.member c spare) ])
    walk seen [] = seen
    walk seen (c : cs)
      | Set.member c seen = walk seen cs
      | otherwise = walk (Set.insert c seen) (Map.findWithDefault [] c refsIn ++ cs)
    remap ids e =
      case mNode e of
        MGlobal c | Just c' <- Map.lookup c ids -> e { mNode = MGlobal c' }
        _ -> mapNumbered (const (remap ids)) e
    -- `mine`: the variables that the host cannot give up; `live`: those that are used after the expression
    redirect mine live e =
      case mNode e of
        MCall h as | MGlobal l <- mNode h, Just v <- Map.lookup l versions, full l as
                   , not (Map.findWithDefault Set.empty l gives `Set.isSubsetOf` Set.union mine live) ->
          let as' = [ redirect mine (Set.union live (usesOf (drop (i + 1) as))) a | (i, a) <- zip [0 ..] as ]
          in e { mNode = MCall h { mNode = MGlobal v } ([ MExpr c (MLocal n) | (n, c) <- Map.findWithDefault [] l caps ] ++ as') }
        MLetVal n x b -> e { mNode = MLetVal n (redirect mine (Set.union live (Set.delete n (usesOf [b]))) x) (redirect mine live b) }
        MCase x bs ->
          let after = Set.unions (live : [ Set.difference (usesOf [b]) (Set.fromList (patVars p)) | (p, b) <- bs ])
          in e { mNode = MCase (redirect mine after x) [ (p, redirect mine live b) | (p, b) <- bs ] }
        MIf bs f ->
          let after i = Set.unions [ live, usesOf (map snd (drop i bs)), usesOf (map fst (drop (i + 1) bs)), usesOf [f] ]
          in e { mNode = MIf [ (redirect mine (after i) c, redirect mine live b) | (i, (c, b)) <- zip [0 ..] bs ] (redirect mine live f) }
        MLam _ _ -> e
        _ -> let cs = children e in mapNumbered (\i -> redirect mine (Set.union live (usesOf (drop (i + 1) cs)))) e
    -- the variables that expressions use, also as captured variables of the closures they refer to
    usesOf es = Set.unions (map uses es)
    uses e = case mNode e of
      MLocal n -> Set.singleton n
      MGlobal c -> maybe Set.empty (Set.fromList . map fst) (Map.lookup c caps)
      _ -> usesOf (children e)
    full l as = fmap (length . mdParams) (Map.lookup l byId) == Just (length as)
    directCalls found e =
      let here = case mNode e of
            MCall h as | MGlobal l <- mNode h, Just d <- Map.lookup l liftable, length (mdParams d) == length as -> l : found
            _ -> found
      in List.foldl' directCalls here (children e)


-- the children of an expression mapped, with their positions (the order of `children`)
mapNumbered :: (Int -> MExpr -> MExpr) -> MExpr -> MExpr
mapNumbered f e = evalState (mapChildrenM (\x -> do { i <- get; put (i + 1); return (f i x) }) e) 0


mapChildrenM :: Monad m => (MExpr -> m MExpr) -> MExpr -> m MExpr
mapChildrenM f e =
  do  node <- case mNode e of
        MLit _ -> same
        MLocal _ -> same
        MGlobal _ -> same
        MKernel _ _ -> same
        MCtor _ _ _ -> same
        MCall h as -> MCall <$> f h <*> mapM f as
        MLam ps b -> MLam ps <$> f b
        MIf bs el -> MIf <$> mapM (\(c, b) -> (,) <$> f c <*> f b) bs <*> f el
        MLetVal n v b -> MLetVal n <$> f v <*> f b
        MSeq a b -> MSeq <$> f a <*> f b
        MCase s bs -> MCase <$> f s <*> mapM (\(p, b) -> (,) p <$> f b) bs
        MAccess x n i -> (\x' -> MAccess x' n i) <$> f x
        MUpdate x fs -> MUpdate <$> f x <*> mapM (\(n, v) -> (,) n <$> f v) fs
        MRecord fs -> MRecord <$> mapM (\(n, v) -> (,) n <$> f v) fs
        MTuple xs -> MTuple <$> mapM f xs
        MList xs -> MList <$> mapM f xs
        MDup vs x -> MDup vs <$> f x
        MDrop vs x -> MDrop vs <$> f x
        MUnpack a c ps x -> MUnpack a c ps <$> f x
        MSpec a cs ps t x -> MSpec a cs ps t <$> f x
        MReuse t kept x -> MReuse t kept <$> f x
        MFreeTok t x -> MFreeTok t <$> f x
        MOwn x -> MOwn <$> f x
      return e { mNode = node }
  where same = return (mNode e)
