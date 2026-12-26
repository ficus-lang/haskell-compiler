{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.VecLoop
  ( vecLoopEnabled
  , zeroOrOne
  , creepersOf
  , hasSelfCall
  )
  where


-- VEC-LOOP (docs/notes/VEC-LOOP.md): three more loop shapes for the stride guard of PT-1 (Firmiana.Mono.StrideGuard; the proofs are in
-- Firmiana.Mono.StrideGuardCheck, which calls the functions here while it reads the loop from its body).
--
--   R1 flipped exit: `if x < e then T else X`, every self tail call in T and none in X, is the loop `x >= e -> X` going up.
--   R2 followers: an Int parameter f that every self tail call passes on as f + s (s the step of the counter x) may stand in an index
--      in place of x. The entry condition adds 0 <= f <= x; both go up by s, so f <= x < e in every turn of F.
--   R3 counters by 0 or 1 (`creepersOf`): an Int parameter g that every self tail call passes on as g, or as g + d with every result
--      of d the literal 0 or 1 (`zeroOrOne`). A loop going up by s >= 1 makes at most e - x turns, so g never passes g0 + (e - x) - 1;
--      the entry condition has 0 <= g <= 2^56 and g + (e - x) <= length v for an index g into v.
--
-- FIRMIANA_NO_VECLOOP=1: none of the three; the claims and the C are those of PT-1.


import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (patVars)
import Firmiana.Mono.Ir
import Firmiana.Mono.RangeGuardCheck (intKernel)
import Firmiana.Mono.Tail (selfCall, selfTailCalls)


vecLoopEnabled :: () -> Bool
vecLoopEnabled () =
  production () && vecLoopEnabledEnv


{-# NOINLINE vecLoopEnabledEnv #-}
vecLoopEnabledEnv :: Bool
vecLoopEnabledEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_VECLOOP"))


-- | how deep calls are followed
maxDepth :: Int
maxDepth = 4


-- | is every result of this Int expression the literal 0 or 1? `fns`: the functions (each call followed at most `maxDepth` deep);
-- `bits`: the names in scope known to be 0 or 1. Anything else (a kernel, a closure, a constructor) is not known: False.
zeroOrOne :: Map.Map CloneId MDef -> Int -> Set.Set String -> MExpr -> Bool
zeroOrOne fns depth bits e =
  mRep e == CI64 &&
  case mNode e of
    MLit (LInt n) -> n == 0 || n == 1
    MLocal n -> Set.member n bits
    MLetVal n v b -> zeroOrOne fns depth (if go v then Set.insert n bits else Set.delete n bits) b
    MSeq _ b -> go b
    MDup _ b -> go b
    MDrop _ b -> go b
    MIf bs f -> all (go . snd) bs && go f
    MCase _ bs -> and [ zeroOrOne fns depth (foldr Set.delete bits (patVars p)) b | (p, b) <- bs ]
    MCall (MExpr _ (MGlobal c)) args
      | depth > 0, Just d <- Map.lookup c fns, mdKind d == Function, length args == length (mdParams d), Just b <- mdBody d ->
          zeroOrOne fns (depth - 1) (Set.fromList [ n | ((n, CI64), a) <- zip (mdParams d) args, go a ]) b
    _ -> False
  where go = zeroOrOne fns depth bits


-- | does this expression make a self call of the loop anywhere?
hasSelfCall :: MDef -> MExpr -> Bool
hasSelfCall d e = Maybe.isJust (selfCall d e) || any (hasSelfCall d) (children e)


-- | the Int parameters (by position, not `counter`) that every self tail call passes on as they are or plus 0 or 1, and at least one
-- call plus something: the counters by 0 or 1 (R3). Names are followed through the scopes: a parameter rebound on the way is not the
-- parameter.
creepersOf :: Map.Map CloneId MDef -> MDef -> Int -> Set.Set Int
creepersOf fns d counter
  | not (vecLoopEnabled ()) = Set.empty
  | otherwise =
      case mdBody d of
        Just b -> creeping (turns Set.empty Set.empty b)
        Nothing -> Set.empty
  where
    creeping ts
      | null ts || length ts /= length (selfTailCalls d) = Set.empty
      | otherwise = Set.fromList [ i | (i, (n, CI64)) <- zip [0 ..] (mdParams d), i /= counter, creeps ts i n ]
    creeps ts i n =
      let ks = [ kind bound bits n (args !! i) | (bound, bits, args) <- ts, length args > i ] in
      length ks == length ts && all (/= Other) ks && elem Grows ks
    -- the self tail calls, with the names bound on the way and those known to be 0 or 1
    turns bound bits e =
      case mNode e of
        _ | Just args <- selfCall d e -> [(bound, bits, args)]
        MIf bs f -> concatMap (turns bound bits) (map snd bs ++ [f])
        MCase _ bs -> concat [ turns (foldr Set.insert bound (patVars p)) (foldr Set.delete bits (patVars p)) b | (p, b) <- bs ]
        MLetVal n v b -> turns (Set.insert n bound) (if zeroOrOne fns maxDepth bits v then Set.insert n bits else Set.delete n bits) b
        MSeq _ b -> turns bound bits b
        MDup _ b -> turns bound bits b
        MDrop _ b -> turns bound bits b
        MFreeTok _ b -> turns bound bits b
        MUnpack _ _ bs b -> turns (foldr Set.insert bound [ n | (n, _, _) <- bs ]) (foldr Set.delete bits [ n | (n, _, _) <- bs ]) b
        MSpec _ _ bs t b ->
          let ns = Maybe.maybeToList t ++ [ n | (n, _, _) <- bs ] in turns (foldr Set.insert bound ns) (foldr Set.delete bits ns) b
        _ -> []
    kind bound bits n a
      | isParam a = Same
      | Just [x, y] <- intKernel "add" a, isParam x, zeroOrOne fns maxDepth bits y = Grows
      | Just [y, x] <- intKernel "add" a, isParam x, zeroOrOne fns maxDepth bits y = Grows
      | otherwise = Other
      where isParam x = case mNode x of { MLocal m -> m == n && not (Set.member n bound); _ -> False }


data Kind = Same | Grows | Other
  deriving (Eq)
