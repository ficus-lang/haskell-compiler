{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.StrGrow
  ( growCall
  )
  where


-- STR-4 (docs/notes/STR-4.md): `++` on two Strings that consumes the operands which die in it. The runtime (fmn_strgrow.h) then lets a long
-- string with one owner grow in place, so a string built in a loop costs time of its length, not of its square.
--
-- Without this rule both operands are borrowed: the pass writes `let r = a ++ b in drop a in r`. Here an operand is consumed (its count goes to
-- the kernel, the drop goes) when
--   * it is an owned variable that nothing uses after the call, or a String field of an owned struct variable that is not used after the call
--     nor by the other operand: the field is taken out of the struct. (Another field used later: Firmiana.Mono.LeafSplit takes the struct apart
--     first, because it counts a field in `++` as consumed; then the field is a variable.)
--   * it is computed for this call (it is not a variable, a field, a literal or a global).
-- A borrowed operand (a borrowed parameter, a pattern variable that is a view, a literal, a global) stays borrowed: nothing takes a count for the
-- sake of this rule, so no other function changes. (Slice 3: Firmiana.Mono.BorrowGrow makes some of these parameters owned.)
--
-- Slice 3: `String.join sep list` consumes a list that dies in it, by the same test; the runtime (fmn_strgrow_join.h) then lets the longest
-- string of the list take the others in, when nothing else holds the list and the string.
--
-- A variable in both operands: `s ++ s` stays as it is (the other operand reads `s` during the call). In `s ++ f s` the count of the left
-- operand is taken before `f s` is evaluated, as every owned argument (Walk.callArgs).
--
-- Switch: `FIRMIANA_NO_STRGROW=1` (Firmiana.Mono.StrAppend). Firmiana.Mono.RcCheck knows the kernels by their signatures; faults: Firmiana.Mono.Rc.MutateGrow.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Borrow (viewRoot)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Rc.Base (Ctx, Env, Live, fvNames, isView, staticValue)
import Firmiana.Mono.StrAppend (isStrAppend, isStrJoin, strGrowKernel, strGrowOn, strGrowParamsOn, strJoinKernel)


-- | the kernel that consumes the dying operands of this call of `++`; `Nothing` for another kernel, and when no operand dies
growCall :: Ctx -> Env -> Live -> String -> Key -> [MExpr] -> Maybe String
growCall ctx env live name key args =
  case args of
    [a, b] | strGrowOn, isStrAppend name key -> strGrowKernel (dies a b) (dies b a)
           | strGrowParamsOn, isStrJoin name, dies b a -> Just strJoinKernel
    _ -> Nothing
  where
    gone n = Map.member n env && not (Set.member n live)
    dies x other
      | staticValue ctx x = False
      | otherwise =
          case mNode x of
            MLocal n -> gone n && not (isView ctx other && Set.member n (fvNames ctx other))
            MAccess r _ _ | CStruct _ <- mRep r, MLocal n <- mNode r -> gone n && not (Set.member n (fvNames ctx other))
            _ | Just _ <- viewRoot x -> False
            _ -> True
