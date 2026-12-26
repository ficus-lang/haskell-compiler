{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Tail
  ( tails
  , hasTails
  , selfCall
  , selfTailCalls
  , exits
  , Jumps
  , jumpsOf
  , takeJump
  , withoutTail
  )
  where


-- The tail positions of a clone's body: the one list of them (RANGE-3 review, S2). A self tail call in such a position is a jump to the
-- head of the loop.
--
-- Firmiana.Mono.RangeGuardCheck and Firmiana.Mono.HoistCheck prove their claims for every jump that this module names, so a jump that the C
-- generator writes and this module does not name would be a jump for which nothing is proved. Firmiana.Mono.CGen.Functions.genRet therefore
-- asks here (`takeJump`) before it writes one; a jump that is not in the list is an error of the compiler, never C.


import qualified Data.Map.Strict as Map
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Ir


-- | the sub-expressions that are in tail position when the expression is, and the others
tails :: MExpr -> ([MExpr], [MExpr])
tails e =
  case mNode e of
    node | withoutTail == Just (tailName node) -> ([], children e)
    MIf bs f -> (map snd bs ++ [f], map fst bs)
    MCase s bs -> (map snd bs, [s])
    MLetVal _ v b -> ([b], [v])
    MSeq a b -> ([b], [a])
    MDup _ b -> ([b], [])
    MDrop _ b -> ([b], [])
    MUnpack _ _ _ b -> ([b], [])
    MSpec _ _ _ _ b -> ([b], [])
    MFreeTok _ b -> ([b], [])
    _ -> ([], children e)


-- | does the value of a part of this expression become the value of the expression?
hasTails :: MExpr -> Bool
hasTails = not . null . fst . tails


-- FAULT INJECTION (FIRMIANA_TAIL_MUTATE=MDrop, firmiana-tests/range3r/tails.py): the list without that entry; the C generator must report the jump
withoutTail :: Maybe String
withoutTail = unsafePerformIO (lookupEnv "FIRMIANA_TAIL_MUTATE")
{-# NOINLINE withoutTail #-}


tailName :: MNode -> String
tailName node =
  case node of
    MIf _ _ -> "MIf"
    MCase _ _ -> "MCase"
    MLetVal _ _ _ -> "MLetVal"
    MSeq _ _ -> "MSeq"
    MDup _ _ -> "MDup"
    MDrop _ _ -> "MDrop"
    MUnpack _ _ _ _ -> "MUnpack"
    MSpec _ _ _ _ _ -> "MSpec"
    MFreeTok _ _ -> "MFreeTok"
    _ -> ""


-- | the arguments, when the expression is a full call of the clone itself
selfCall :: MDef -> MExpr -> Maybe [MExpr]
selfCall d e =
  case mNode e of
    MCall (MExpr _ (MGlobal c)) args | c == mdClone d, length args == length (mdParams d) -> Just args
    _ -> Nothing


-- | the arguments of every self tail call (the jumps back to the head of the loop)
selfTailCalls :: MDef -> [[MExpr]]
selfTailCalls d = maybe [] (go . leaves) (mdBody d)
  where go es = [ args | e <- es, Just args <- [selfCall d e] ]


-- | the exits: the expressions in tail position that are not a self tail call
exits :: MDef -> MExpr -> [MExpr]
exits d body = [ e | e <- leaves body, Nothing <- [selfCall d e] ]


-- the ends of the paths through an expression
leaves :: MExpr -> [MExpr]
leaves e = case fst (tails e) of { [] -> [e]; ts -> concatMap leaves ts }


-- | the jumps of a body that are not written yet, by their arguments
type Jumps = Map.Map String Int


jumpsOf :: MDef -> Jumps
jumpsOf d = Map.fromListWith (+) [ (show args, 1) | args <- selfTailCalls d ]


-- | one jump with these arguments is written; Nothing: the list does not have it (or not that often)
takeJump :: [MExpr] -> Jumps -> Maybe Jumps
takeJump args jumps =
  case Map.lookup key jumps of
    Just n | n > 0 -> Just (Map.insert key (n - 1) jumps)
    _ -> Nothing
  where key = show args
