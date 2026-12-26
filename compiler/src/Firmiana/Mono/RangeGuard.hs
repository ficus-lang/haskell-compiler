{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.RangeGuard
  ( rangeGuardProgram
  , rangeGuardEnabled
  , copiedLoops
  )
  where


-- RANGE-3: the bounds tests of a loop over a range, made once before the loop (docs/RANGE-CHECKS-DESIGN.md).
--
-- This pass (after Firmiana.Mono.Hoist, counted builds only) changes no clone. It finds the loops and writes down a claim for each
-- (`RangeClaim`, `mpGuards`): which parameter is the state of the range, which names are the element plus an offset, which names
-- have the length of which parameter. Firmiana.Mono.RangeGuardCheck proves the claims and defines the fast loop F;
-- Firmiana.Mono.CGen.RangeGuard writes the condition and F. The pass asks the checker before it keeps a claim, so what it cannot prove
-- costs speed and nothing else; the compiler then checks the whole program again (Firmiana.Mono.RcCheck).
--
-- FIRMIANA_NO_RANGEGUARD=1 turns it off. Counters (FIRMIANA_KNOWN_STATS=1): "range-guard" and one "range-guard-refused-.." per reason.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (captures)
import Firmiana.Mono.Ir
import Firmiana.Mono.Known (nodeCount)
import Firmiana.Mono.RangeGuardCheck
import Firmiana.Mono.Reenter (comesBack)
import Firmiana.Mono.Tail (selfTailCalls)


rangeGuardEnabled :: () -> Bool
rangeGuardEnabled () =
  production () && rangeGuardEnabledEnv


{-# NOINLINE rangeGuardEnabledEnv #-}
rangeGuardEnabledEnv :: Bool
rangeGuardEnabledEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_RANGEGUARD"))


-- | the greatest size of F
maxNodes :: Int
maxNodes = 80


-- | the program with its claims, and the counters. `unswitched`: Firmiana.Mono.KnownAlt has copied loops in this program
rangeGuardProgram :: Bool -> MProgram -> (MProgram, [(String, Int)])
rangeGuardProgram unswitched program
  | not (rangeGuardEnabled ()) = (program, [])
  | otherwise =
      ( program { mpGuards = Map.fromList [ (c, u) | (c, Right u) <- results ] }
      , Map.toList (Map.fromListWith (+) [ (either ("range-guard-refused-" ++) (const "range-guard") r, 1) | (_, r) <- results ]) )
  where
    clones = mpClones program
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    caps = captures clones
    loops = Set.fromList [ mdClone d | d <- clones, mdKind d == Function, not (null (selfTailCalls d)) ]
    back = comesBack program
    copies = if unswitched then Set.unions [ copiedLoops byId loops b | d <- clones, Just b <- [mdBody d] ] else Set.empty
    -- the calls of every loop from elsewhere, each with the `let`s of the caller
    calls = Map.fromListWith (++)
              [ (c, [(knownLets d, args)]) | d <- clones, Just b <- [mdBody d], (c, args) <- callsIn b, c /= mdClone d, Set.member c loops ]
    results =
      [ (mdClone d, r)
      | d <- clones, Set.member (mdClone d) loops, Just (mdClone d) /= mpMain program
      , Just r <- [guardOf (Map.findWithDefault [] (mdClone d) calls) d] ]

    -- Nothing: no loop over a counted range, or one without a bounds test
    guardOf sites d =
      do  body <- mdBody d
          (i, (k, x, w)) <- Maybe.listToMaybe (rangeState d body)
          let base = RangeClaim i k x w "Int" 1 Nothing Set.empty Map.empty Map.empty Map.empty
              cx0 = context byId d base
              nexts = [ countedNext cx0 k x (args !! i) | args <- selfTailCalls d ]
          (ty, stepE) <- case sequence nexts of { Just (n : _) -> Just n; _ -> Nothing }
          let named = names byId d base { rgType = ty }
              cx = cx0 { cxClaim = named }
              tests = testsOf body
              -- the tests that use the index of the range, with each index as "the element plus c" (Nothing: it is something else)
              onIndex = [ (cs, vectorOf cx v) | (is, v) <- tests, let cs = map (indexOf cx) is, any Maybe.isJust cs ]
          if null onIndex then Nothing else Just (decide sites d body cx named stepE onIndex)

    decide sites d body cx named stepE onIndex
      | not (namesApart (map fst (Map.findWithDefault [] (mdClone d) caps)) d [rgCount named, rgElem named, rgWhole named]) = Left "names"
      | Set.member (mdClone d) copies = Left "copied"
      | Maybe.isJust (Map.lookup (mdClone d) (mpUnique program) >>= ucDispatch) = Left "dispatch"
      | any (`Set.member` loops) [ c | (c, _) <- callsIn body, c /= mdClone d ] = Left "inner-loop"
      | Map.null roots = Left refusal
      | back (mdClone d) = Left "comes-back"
      | otherwise =
          case stepOf cx d sites stepE of
            Nothing -> Left "step"
            Just (n, p) ->
              let u = named { rgStep = n, rgStepParam = p, rgRoots = roots }
                  fast = fastBody (context byId d u) body
              in
              if n == 0 || n <= negate (2 ^ (63 :: Int)) || n >= 2 ^ (63 :: Int) then Left "step"
              else if nodeCount fast > maxNodes then Left "size"
              else if not (hoistNamesKept d fast) then Left "hoist"
              else if not (null (claimErrors byId caps d u)) then Left "check"
              else Right u
      where
        -- the same vector (by its length) comes back at each self tail call
        steady r = all (\args -> vectorOf cx (args !! r) == Just r) (selfTailCalls d)
        -- a vector is claimed for the tests whose every index is the element plus a literal: the checker wants all the indices of a
        -- `swap`, and a claim it refuses for one vector would cost the others their guard (RANGE-3 review, S3)
        roots = Map.fromListWith (\(a, b) (a', b') -> (min a a', max b b'))
                  [ (r, (minimum cs, maximum cs)) | (ms, Just r) <- onIndex, Just cs <- [sequence ms], all ((<= maxOffset) . abs) cs, steady r ]
        refusal
          | not (any (maybe False steady . snd) onIndex) = "vector"
          | or [ all Maybe.isJust ms | (ms, Just r) <- onIndex, steady r ] = "offset"
          | otherwise = "index"

    hoistNamesKept d fast =
      case Map.lookup (mdClone d) (mpUnique program) of
        Nothing -> True
        Just u -> Set.isSubsetOf (ucNames u) (Set.fromList (map fst (mdParams d) ++ map fst (lets fast)))

    -- the step: a literal, or a parameter passed on unchanged that every caller sets to the same literal
    stepOf cx d sites e =
      case (constant cx e, mNode e) of
        (Just n, _) -> Just (n, Nothing)
        (_, MLocal p)
          | Just j <- List.findIndex (\(q, c) -> q == p && c == CI64) (mdParams d)
          , all (\args -> isName p (args !! j)) (selfTailCalls d)
          , ns@(_ : _) <- [ if j < length args then constant cx { cxLets = ls } (args !! j) else Nothing | (ls, args) <- sites ]
          , [Just n] <- List.nub ns -> Just (n, Just j)
        _ -> Nothing
    isName p a = case mNode a of { MLocal q -> p == q; _ -> False }


-- the parameter with the state of a counted range and the names of its parts
rangeState :: MDef -> MExpr -> [(Int, (String, String, String))]
rangeState d e =
  (case mNode e of
     MCase s [(MPat _ (PTuple [MPat _ (PVar k), MPat _ (PVar x), MPat _ (PVar w)]), _)]
       | MLocal n <- mNode s, Just i <- List.elemIndex (n, CStruct [CI64, CI64, CEnum]) (mdParams d) -> [(i, (k, x, w))]
     _ -> [])
  ++ concatMap (rangeState d) (children e)


-- the names that are the element, the element plus a literal, or have the length of a parameter: until nothing is added
names :: Map.Map CloneId MDef -> MDef -> RangeClaim -> RangeClaim
names byId d u0 = go start
  where
    start = u0 { rgElems = Set.singleton (rgElem u0)
               , rgIndex = if rgType u0 == "Int" then Map.singleton (rgElem u0) 0 else Map.empty
               , rgVecs = Map.fromList [ (n, i) | (i, (n, CRef)) <- zip [0 ..] (mdParams d) ] }
    cx0 = context byId d u0
    bound = Map.toList (knownLets d)
    go u =
      let cx = cx0 { cxClaim = u }
          u' = u { rgElems = Set.union (rgElems u) (Set.fromList [ n | (n, v) <- bound, mRep v == CI64, isElem cx v ])
                 , rgIndex = Map.union (rgIndex u) (Map.fromList [ (n, c) | (n, v) <- bound, mRep v == CI64, Just c <- [indexOf cx v] ])
                 , rgVecs = Map.union (rgVecs u) (Map.fromList [ (n, i) | (n, v) <- bound, mRep v == CRef, Just i <- [vectorOf cx v] ]) }
      in if u' == u then u else go u'


-- the bounds tests of a body: indices and vector
testsOf :: MExpr -> [([MExpr], MExpr)]
testsOf e =
  maybe [] (\(i, v) -> [([i], v)]) (indexTest e) ++ maybe [] (: []) (updateTests e) ++ concatMap testsOf (children e)


callsIn :: MExpr -> [(CloneId, [MExpr])]
callsIn e =
  (case mNode e of { MCall (MExpr _ (MGlobal c)) args -> [(c, args)]; _ -> [] }) ++ concatMap callsIn (children e)


-- the loops that Firmiana.Mono.KnownAlt made of one: clones of one definition called from two alternatives of one choice
copiedLoops :: Map.Map CloneId MDef -> Set.Set CloneId -> MExpr -> Set.Set CloneId
copiedLoops byId loops e =
  Set.unions (here : map (copiedLoops byId loops) (children e))
  where
    here =
      case mNode e of
        MIf bs f -> among (f : map snd bs)
        MCase _ bs -> among (map snd bs)
        _ -> Set.empty
    among alts =
      let found = [ Map.fromListWith Set.union [ (mdName d, Set.singleton c) | (c, _) <- callsIn a, Set.member c loops, Just d <- [Map.lookup c byId] ] | a <- alts ]
          twice = Map.filter (> (1 :: Int)) (Map.fromListWith (+) [ (n, 1) | m <- found, n <- Map.keys m ])
      in Set.unions [ cs | m <- found, (n, cs) <- Map.toList m, Map.member n twice ]
