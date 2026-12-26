{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.RangeGuard
  ( fastBranch
  , fastComment
  , entryTest
  )
  where


-- RANGE-3 (docs/RANGE-CHECKS-DESIGN.md): the condition at the entry of a loop over a range, and the name of its fast loop F.
--
-- The condition is computed in Int, on the element as the loop's own index sees it (after the type's `toInt`). No term of it wraps:
--
--   * offsets are at most 2^31 either way (RangeGuardCheck.maxOffset) and a length is below 2^62 (it is the size of memory in use),
--     so `len - c` and `low = - c` are exact;
--   * `k - 1` is computed after `k > 0`;
--   * `top - 1 - x` after `low <= x && x < top`, with low >= -2^31: between 0 and len + 2^32. Counting down `x - low`: the same;
--   * the last element in its type, `max - x`: only for types of at most 32 bits, whose elements are small;
--   * the division is of two numbers >= 0 and > 0 (the step's negation exists, RangeGuardCheck), so it rounds down.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe

import Firmiana.Mono.CGen.CText (functionName, localName)
import Firmiana.Mono.Ir
import Firmiana.Mono.RangeGuardCheck (elemType)
import qualified Firmiana.Mono.Sized as Sized


-- | the C variable that says whether the call runs in the fast loop
fastFlag :: String
fastFlag = "rg_fast"


-- | the condition of the branch to the fast loop. Told to be likely: else GCC takes the fast loop for the rare path and puts it out of line, not
-- aligned, with a jump more in each turn (up to 2 times slower, depending on where it lands). TinyC knows the builtin too
fastBranch :: String
fastBranch = "__builtin_expect(" ++ fastFlag ++ ", 1)"


fastComment :: MDef -> String
fastComment d = "/* range guard: " ++ functionName d ++ " without the bounds tests that the condition has made */"


-- | the statements at the entry of the function: the condition (the fast loop itself: Firmiana.Mono.CGen.Functions)
entryTest :: MDef -> RangeClaim -> [String]
entryTest d u =
  [ "int64_t rg_x = " ++ elemInt ++ ";"
  , "int " ++ fastFlag ++ " = " ++ List.intercalate " && " conds ++ ";" ]
  where
    param i = localName (fst (mdParams d !! i))
    state = param (rgState u)
    sized = elemType u
    elemInt = Maybe.fromMaybe (state ++ ".f1") (sized >>= \s -> Sized.kernelC (Sized.kernelId s "toInt") [state ++ ".f1"])
    step = rgStep u
    roots = Map.toList (rgRoots u)
    bits = maybe 64 Sized.bitsOf sized
    signed = maybe True Sized.isSigned sized
    (tmin, tmax) = if signed then (negate (2 ^ (bits - 1)), 2 ^ (bits - 1) - 1) else (0, 2 ^ bits - 1) :: (Integer, Integer)
    low = maximum (tmin : [ negate lo | (_, (lo, _)) <- roots ])          -- every index of every vector is >= 0
    tops = [ offset ("FMN_VECTOR_LEN(" ++ param i ++ ")") hi | (i, (_, hi)) <- roots ]
    offset t c | c == 0 = t
               | c > 0 = "(" ++ t ++ " - " ++ int c ++ ")"
               | otherwise = "(" ++ t ++ " + " ++ int (negate c) ++ ")"
    minus a n | n == 0 = a
              | n > 0 = "(" ++ a ++ " - " ++ int n ++ ")"
              | otherwise = "(" ++ a ++ " + " ++ int (negate n) ++ ")"
    over a n = if n == 1 then a else a ++ " / " ++ int n
    left = state ++ ".f0 - 1"
    conds =
      [ state ++ ".f0 > 0", "!" ++ state ++ ".f2" ]
      ++ [ param i ++ " == " ++ signedInt step | Just i <- [rgStepParam u] ]
      ++ [ "rg_x >= " ++ signedInt low ]
      ++ [ "rg_x < " ++ t | t <- tops ]
      ++ (if step > 0
            then [ left ++ " <= " ++ over ("(" ++ t ++ " - 1 - rg_x)") step | t <- tops ]
                 ++ [ left ++ " <= " ++ over ("(" ++ int tmax ++ " - rg_x)") step | bits < 64 ]
            else [ left ++ " <= " ++ over (minus "rg_x" low) (negate step) ])
    int n = "INT64_C(" ++ show n ++ ")"
    signedInt n = if n < 0 then "-" ++ int (negate n) else int n
