{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.StrideGuard
  ( strideGuardProgram
  , strideGuardEnabled
  )
  where


-- PT-1: the bounds tests of a plain tail loop, made once before the loop (docs/notes/PT-1.md).
--
--     markStride byte to stride bit page =
--         if byte >= to then page else markStride (byte + stride) to stride bit (markBit (8 * byte + bit) page)
--
-- Firmiana.Mono.RangeGuard does this for the loops over a range (`Iter`); this pass comes after it and leaves the loops that it has claimed
-- alone. It finds the loops with a counter, an end and a step, and the tests whose index is (a * counter + c) >> k, writes a claim for
-- each (`StrideClaim`, `mpStrides`), and adds the copies without tests of the helper functions that the fast loop calls. It changes no
-- clone. Firmiana.Mono.StrideGuardCheck has the rules, proves the claims and makes the fast loop; the pass asks it before it keeps a claim, so
-- what is not proved costs speed and nothing else. Firmiana.Mono.CGen.StrideGuard writes the condition.
--
-- FIRMIANA_NO_STRIDEGUARD=1 turns it off. Counters (FIRMIANA_KNOWN_STATS=1): "stride-guard", "stride-guard-copies", and one
-- "stride-guard-refused-.." per reason; GG-1: "stride-guard-bounds" (the bound tests claimed) and "stride-guard-facts". Counted builds only (as
-- RangeGuard).


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Free (captures)
import Firmiana.Mono.Ir
import Firmiana.Mono.Known (nodeCount)
import Firmiana.Mono.RangeGuard (copiedLoops)
import Firmiana.Mono.RangeGuardCheck (lets)
import Firmiana.Mono.Reenter (comesBack)
import Firmiana.Mono.StrideGuardCheck
import Firmiana.Mono.QueryBound (queryBoundEnabled, udivEnabled)
import Firmiana.Mono.Tail (selfTailCalls)


strideGuardEnabled :: () -> Bool
strideGuardEnabled () =
  production () && strideGuardEnabledEnv


{-# NOINLINE strideGuardEnabledEnv #-}
strideGuardEnabledEnv :: Bool
strideGuardEnabledEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_STRIDEGUARD"))


-- | the greatest size of F with the copies made for it; VEC-LOOP: of a loop with followers or a flipped exit (an unrolled loop over
-- several cursors, Sieve.Cull8)
maxNodes, maxNodesVecLoop :: Int
maxNodes = 120
maxNodesVecLoop = 480


-- the claims so far, the copies so far, and the number of the next clone
data Found = Found [(CloneId, Either String StrideClaim)] [Copy] Int


-- | the program with its claims and the copies, and the counters. `unswitched`: Firmiana.Mono.KnownAlt has copied loops in this program
strideGuardProgram :: Bool -> MProgram -> (MProgram, [(String, Int)])
strideGuardProgram unswitched program
  | not (strideGuardEnabled ()) || null loops = (program, [])
  | otherwise =
      ( program { mpClones = concat [ d : Map.findWithDefault [] (mdClone d) newDefs | d <- clones ]
                , mpUnique = Map.union (mpUnique program) newClaims
                , mpStrides = Map.fromList [ (c, u) | (c, Right u) <- results ] }
      , Map.toList (Map.fromListWith (+) ([ (either ("stride-guard-refused-" ++) (const "stride-guard") r, 1) | (_, r) <- results ]
                                          ++ [ ("stride-guard-copies", 1) | _ <- copies ]
                                          ++ [ ("stride-guard-bounds", length (sgBounds u)) | (_, Right u) <- results, not (null (sgBounds u)) ]
                                          ++ [ ("stride-guard-facts", length (sgFacts u)) | (_, Right u) <- results, not (null (sgFacts u)) ])) )
  where
    clones = mpClones program
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    caps = captures clones
    hs = helpersOf program caps
    loops = [ d | d <- clones, mdKind d == Function, Just (mdClone d) /= mpMain program, not (Map.member (mdClone d) (mpGuards program))
                , not (null (selfTailCalls d)), testsAnywhere hs d ]
    loopIds = Set.fromList [ mdClone d | d <- clones, mdKind d == Function, not (null (selfTailCalls d)) ]
    back = comesBack program
    doubled = if unswitched then Set.unions [ copiedLoops byId loopIds b | d <- clones, Just b <- [mdBody d] ] else Set.empty
    firstNew = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
    Found reversed copies _ = List.foldl' visit (Found [] [] firstNew) loops
    results = reverse reversed

    newDefs = Map.fromListWith (flip (++)) [ (cpOrigin x, [copyDef o x]) | x <- copies, Just o <- [Map.lookup (cpOrigin x) byId] ]
    copyDef o x = o { mdClone = cpClone x, mdBody = Just (cpBody x), mdTwin = Nothing }
    -- a copy of a function that knows a vector to be unique knows it too (Firmiana.Mono.HoistCheck proves it again)
    newClaims = Map.fromList [ (cpClone x, u { ucNames = Set.intersection (ucNames u) (namesOf (copyDef o x)) })
                             | x <- copies, Just o <- [Map.lookup (cpOrigin x) byId], Just u <- [Map.lookup (cpOrigin x) (mpUnique program)] ]

    visit (Found done made next) d =
      case claimOf made next d of
        Left why -> Found ((mdClone d, Left why) : done) made next
        Right (u, made', next') -> Found ((mdClone d, Right u) : done) made' next'

    -- GG-1: with the ranges (Firmiana.Mono.QueryBound) when they are on, else (or when that claim is refused) as VEC-LOOP
    -- A bound test adds `length > sup` to the entry condition, which a call can fail although every other term holds (an index that is out
    -- of range in every turn): the loop would be lost. So a claim with bound tests is taken only where no claim without the ranges exists.
    claimOf made next d =
      case attempt True made next d of
        Right r@(u, _, _) ->
          if not boundsUsed then attempt False made next d
          else if null (sgBounds u) then Right r
          else either (const (Right r)) Right (attempt False made next d)
        Left _ -> attempt False made next d
    boundsUsed = queryBoundEnabled () || udivEnabled ()

    attempt ranges made next d =
      do  sh <- shapeOf hs byId d
          let (_, seen) = stripLoop hs d sh ranges [] [] [] Nothing
              known = [ [ testOf sh f vec | f <- forms ] | (forms, vec) <- reverse (srSeen seen) ]
              -- a test goes when all its indices can (a `swap` has two)
              tests = List.nub [ t | ts <- known, all isRight ts, Right t <- ts ]
              reasons = [ why | ts <- known, Left why <- ts ]
              -- GG-1: the tests that the ranges of their indices prove (Firmiana.Mono.QueryBound)
              bounds = List.nub (reverse (srSeenB seen))
              (fast, sr) = stripLoop hs d sh ranges tests bounds made (Just next)
              fresh = drop (length made) (srCopies sr)
              -- VEC-LOOP: the followers and counters by 0 or 1 that the tests stand on, in the order of the tests
              on set = List.nub [ siBase t | t <- tests, Set.member (siBase t) set ]
              u = StrideClaim (shCounter sh) (shUp sh) (shEnd sh) (shStep sh) tests (srUsed sr) (on (shFollowers sh)) (on (shCreepers sh))
                              bounds (Set.toAscList (srNeeds sr)) (ranges && boundsUsed)
              withCopies = Map.union byId (Map.fromList [ (cpClone x, copyDef o x) | x <- srCopies sr, Just o <- [Map.lookup (cpOrigin x) byId] ])
              refuse
                | null tests && null bounds = Just (Maybe.fromMaybe "index" (List.find (`elem` reasons) ["vector", "offset"]))
                | Set.member (mdClone d) doubled = Just "copied"
                | Maybe.isJust (Map.lookup (mdClone d) (mpUnique program) >>= ucDispatch) = Just "dispatch"
                | back (mdClone d) = Just "comes-back"
                | nodeCount fast + sum [ nodeCount (cpBody x) | x <- fresh ] > limit = Just "size"
                | not (hoistNamesKept d fast) = Just "hoist"
                | not (null (strideErrors hs withCopies d u)) = Just "check"
                | otherwise = Nothing
              -- GG-1: a loop with bound tests or unsigned divisions calls copies of a whole query (Gourdon's countAt: four helpers)
              limit = if shFlipped sh || not (Set.null (shFollowers sh)) || not (null bounds) || srRewrites sr > 0 then maxNodesVecLoop else maxNodes
          case refuse of
            Just why -> Left why
            Nothing -> Right (u, srCopies sr, Maybe.fromMaybe next (srNext sr))
    isRight r = case r of { Right _ -> True; Left _ -> False }

    hoistNamesKept d fast =
      case Map.lookup (mdClone d) (mpUnique program) of
        Nothing -> True
        Just u -> Set.isSubsetOf (ucNames u) (namesOf d { mdBody = Just fast })
    namesOf d = Set.fromList (map fst (mdParams d) ++ maybe [] (map fst . lets) (mdBody d))
