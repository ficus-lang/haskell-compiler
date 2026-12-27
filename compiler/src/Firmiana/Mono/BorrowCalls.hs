{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.BorrowCalls
  ( callerRule
  , Passed
  , CallFacts
  , callFacts
  , startPassed
  , morePassed
  , isPassed
  )
  where


-- REUSE-2, slice 2c (a): the reuse rule of Firmiana.Mono.Borrow owns a parameter only if some call can pass it a unique value
-- (docs/notes/REUSE-2-REVIEW.md, the lisp loss).
--
-- Slice 2b owns the scrutinee of every reuse candidate. Where every caller passes a VIEW (a part of a value that the caller only
-- borrows: a tree that an interpreter walks, an element of its vector), the caller takes a count for the call, so the cell is always
-- shared: the token is never made and the call costs a dup and a drop.
--
-- The analysis gives each value a LEVEL:
--
--   0  a view: something else holds it too. A captured variable, a literal, a constructor without arguments, a top level value, a
--      variable that is used again, a parameter that is borrowed or that only gets views, and what is read out of one of these;
--   1  a new cell whose contents are views: `Just (unsafeGet i v)`, the result of `Vector.get`;
--   2  a value that may be unique with all that is in it: also whatever is not known (the results of kernels and of unknown functions).
--
-- The variables of a pattern get level 2 from a cell of level 2, and are views otherwise. The levels of the parameters (the most that
-- a call passes) and of the results of all clones are one least fixed point (`Passed`). It uses which parameters are owned, which the
-- borrow inference is finding, so it goes on in each round of that one (`morePassed`): more owned parameters only give higher levels.
-- A clone that is used as a value (a closure passes owned arguments), or that nobody in the program names, gets level 2.
--
-- A parameter that this rule leaves borrowed can cost a tail call of a recursive group: `case Vector.get i v of Just x -> pong x` has to
-- drop the `Just` after a call that borrows `x`. `Firmiana.Mono.BorrowPath.groupTailOwned` owns such a parameter again (its `before` is
-- the inference without this rule).
--
-- The other rules of Firmiana.Mono.Borrow are as before: they own a parameter whatever its callers pass. A wrong level can cost counts,
-- never make them wrong. `FIRMIANA_NO_REUSE_CALLERS=1` turns the rule off.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.DevBuild (production)
import Firmiana.Mono.BorrowFlow (Flow, Found, flowOf, levels)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


callerRule :: () -> Bool
callerRule () =
  production () && callerRuleEnv


{-# NOINLINE callerRuleEnv #-}
callerRuleEnv :: Bool
callerRuleEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_REUSE_CALLERS"))


-- | the levels above 0 of the parameters (clone, position) and of the results
data Passed =
  Passed
    { paParams :: Map.Map (CloneId, Int) Int
    , paResults :: Map.Map CloneId Int
    }


isPassed :: Passed -> CloneId -> Int -> Bool
isPassed p c i = Map.member (c, i) (paParams p)


-- | what the analysis needs of the program: a property of the bodies, not of the ownership
data CallFacts =
  CallFacts
    { cfFlows :: Map.Map CloneId Flow                        -- the bodies (Firmiana.Mono.BorrowFlow)
    , cfUsers :: Map.Map CloneId [CloneId]                   -- the clones that name a clone
    , cfOpen :: Set.Set CloneId                              -- the clones whose callers are not all known
    }


callFacts :: Map.Map CloneId [(String, Class)] -> [MDef] -> CallFacts
callFacts caps clones =
  CallFacts (Map.fromList [ (c, flowOf caps kinds b) | (c, b) <- bodies ]) users (Set.union asValue (Set.fromList [ mdClone d | d <- clones, not (Map.member (mdClone d) users) ]))
  where
    kinds = Map.fromList [ (mdClone d, (mdKind d, length (mdParams d))) | d <- clones ]
    bodies = [ (mdClone d, b) | d <- clones, Just b <- [mdBody d] ]
    users = Map.fromListWith (++) [ (c, [u]) | (u, b) <- bodies, c <- Set.toList (Set.fromList (exprRefs b)) ]
    asValue = Set.fromList (concatMap (values . snd) bodies)
    -- the clones an expression names other than as the head of a call with all its arguments
    values e =
      case mNode e of
        MGlobal c -> [c]
        MCall h args | MGlobal c <- mNode h, Just (_, n) <- Map.lookup c kinds, length args == n -> concatMap values args
        _ -> concatMap values (children e)


-- | the levels for the clones as they are at the start of the inference
startPassed :: CallFacts -> Map.Map CloneId MDef -> Passed
startPassed facts clones =
  fst (morePassed facts clones (Map.keysSet clones) (Passed open Map.empty))
  where
    open = Map.fromList [ ((mdClone d, i), 2) | d <- Map.elems clones, Set.member (mdClone d) (cfOpen facts), i <- [0 .. length (mdParams d) - 1] ]


-- | the levels after the parameters of the clones in `dirty` changed; and the clones with a parameter that is passed (`isPassed`) only now
--
-- CS-9: one clone after another, and each sees what those before it raised (before, a round saw only the levels of the round before it
-- and collected what every call passes). The levels only grow and the fixed point is the least one, so the order does not matter.
-- A round takes the clones of `dirty` in their order; one that has to be looked at again and has had its turn is left to the next round.
morePassed :: CallFacts -> Map.Map CloneId MDef -> Set.Set CloneId -> Passed -> (Passed, Set.Set CloneId)
morePassed facts byId dirty0 passed0 = go dirty0 passed0 Set.empty
  where
    go dirty passed news =
      if Set.null dirty then (passed, news) else
      let (passed', next, news') = List.foldl' (visit dirty) (passed, Set.empty, news) (Set.toList dirty)
      in go next passed' news'
    visit dirty (passed, next, news) c =
      case Map.lookup c byId of
        Nothing -> (passed, next, news)
        Just d ->
          let (level, found) = levelsOf facts passed d
              up = level > Map.findWithDefault 0 c (paResults passed)
              results = if up then Map.insert c level (paResults passed) else paResults passed
              users = if up then Map.findWithDefault [] c (cfUsers facts) else []
              (params, raised, news') = List.foldl' raise (paParams passed, users, news) found
              later = List.foldl' (\set u -> if u > c && Set.member u dirty then set else Set.insert u set) next raised
          in (Passed params results, later, news')
    raise (params, raised, news) (k@(c, _), l) =
      case Map.lookup k params of
        Nothing -> (Map.insert k l params, c : raised, Set.insert c news)
        Just l0 | l > l0 -> (Map.insert k l params, c : raised, news)
        _ -> (params, raised, news)


-- | the level of the result of a clone, and what the calls in its body pass, by the ownership of its parameters as it is now
levelsOf :: CallFacts -> Passed -> MDef -> (Int, Found)
levelsOf facts passed d =
  case Map.lookup (mdClone d) (cfFlows facts) of
    Nothing -> (2, [])
    -- a variable that nothing in the body binds is captured: borrowed, but in a twin (Firmiana.Mono.Twin)
    Just flow -> levels (\c -> Map.findWithDefault 0 c (paResults passed)) (if mdCapsOwned d then 2 else 0) (Map.fromList (zipWith param [0 ..] (zip (mdParams d) (paramOwns d)))) flow
  where
    param i ((n, _), o) = (n, if o == Owned then Map.findWithDefault 0 (mdClone d, i) (paParams passed) else 0)
