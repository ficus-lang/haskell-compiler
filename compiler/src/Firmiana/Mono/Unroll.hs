{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Unroll
  ( unrollEnabled
  , Plan(..)
  , unrollPlan
  , unrollBy
  , maxTurn
  )
  where


-- GG-1 rule 3 (docs/notes/GG-1.md): the fast loop F of a stride guard (Firmiana.Mono.StrideGuard) whose turn is small is written with its
-- turn 4 times behind one test (Firmiana.Mono.CGen.Functions):
--
--     for (;;) {
--       while (x + 3 * s < e) { do { T } while (0);  do { T } while (0);  do { T } while (0);  do { T } while (0); }
--       if (x >= e) X else T                                        -- F as it is
--     }
--
-- F's claim has proved that every turn passes x + s (s a literal here) and e unchanged, and its condition that 0 <= x < e <= 2^56 at
-- the entry; so x + 3s cannot wrap, and when it is below e the exit test is false in the next 4 turns, which are T. In a copy of T its
-- jump to the head (`continue`) leaves the `do { } while (0)`, so the next copy is the next turn; a `return` in T returns as in F.
-- Gourdon's compaction (one store and one compare a turn) was a test and a jump a turn more than its Haskell (GOURDON-GAP).
--
-- Only when F's body is the exit test itself (nothing before it, which a copy of T would leave out), the loop goes up by a literal step
-- of at most 2^10, and T has at most `maxTurn` nodes and calls only functions (no closure, no kernel that takes one). FIRMIANA_NO_UNROLL=1
-- turns it off.


import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Ir
import Firmiana.Mono.Known (nodeCount)


unrollEnabled :: () -> Bool
unrollEnabled () =
  production () && unrollEnabledEnv


{-# NOINLINE unrollEnabledEnv #-}
unrollEnabledEnv :: Bool
unrollEnabledEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_UNROLL"))


unrollBy :: Int
unrollBy = 4


maxTurn :: Int
maxTurn = 48


-- | the counter (a parameter), its literal step, the end, and T
data Plan = Plan { upCounter :: Int, upStep :: Integer, upEnd :: StrideTerm, upTurn :: MExpr }


-- | the plan for F (the body after the claim's strip) of a claimed loop
unrollPlan :: MDef -> StrideClaim -> Maybe Plan
unrollPlan fast u
  | not (unrollEnabled ()) || not (sgUp u) = Nothing
  | otherwise =
      case (sgStep u, mdBody fast >>= turnOf) of
        (StrideLit s, Just t) | s >= 1, s <= 1024, nodeCount t <= maxTurn, plain t -> Just (Plan (sgCounter u) s (sgEnd u) t)
        _ -> Nothing
  where
    x = fmap fst (lookupAt (sgCounter u) (mdParams fast))
    -- the exit test, `x >= e` (or `e <= x`) with the turn behind it, or (VEC-LOOP R1) `x < e` (or `e > x`) with the turn in front
    turnOf b =
      case mNode b of
        MIf [(c, t)] _ | isTest ["lt", "gt"] c -> Just t
        MIf ((c, _) : bs) f | isTest ["ge", "le"] c -> Just (if null bs then f else b { mNode = MIf bs f })
        _ -> Nothing
    isTest ops c =
      case mNode c of
        MCall (MExpr _ (MKernel k _)) [a, e] ->
          or [ k == "elm/core:Basics." ++ op && onCounter op a e | op <- ops ]
        _ -> False
    -- the counter on the left of >= and <, on the right of <= and >
    onCounter op a e = case (op, mNode a, mNode e) of
                         ("ge", MLocal n, _) -> Just n == x
                         ("lt", MLocal n, _) -> Just n == x
                         ("le", _, MLocal n) -> Just n == x
                         ("gt", _, MLocal n) -> Just n == x
                         _ -> False
    lookupAt i xs = case drop i xs of { y : _ | i >= 0 -> Just y; _ -> Nothing }
    -- no closure in T (its C would be made 4 times; a lambda's lifted clone once)
    plain e = case mNode e of { MLam _ _ -> False; _ -> all plain (children e) }
