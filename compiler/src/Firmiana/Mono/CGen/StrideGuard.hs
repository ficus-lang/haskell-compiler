{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.StrideGuard
  ( entryTest
  , fastComment
  )
  where


-- PT-1 (docs/notes/PT-1.md): the condition at the entry of a plain tail loop. For a counter x, an end e, a step s and tests of the index
-- (a * x + c) >> k against the length of v:
--
--     up:    x >= 0  &&  x < e  &&  e <= 2^56  &&  s > 0  &&  s <= 2^62  &&  c >= 0  &&  c <= 2^61  &&  ((a * (e - 1) + c) >> k) < length v
--     down:  e >= 0  &&  x >= e  &&  x <= 2^56                          &&  c >= 0  &&  c <= 2^61  &&  ((a * x + c) >> k) < length v
--
-- (the terms of c and the last one for each test; a term about a literal is left out, Firmiana.Mono.StrideGuardCheck has tested the literal).
--
-- No term overflows: c is the program's own wrapping sum, computed first with wrapping operations. `&&` evaluates from the left, so
-- e - 1 is computed only for 0 <= x < e, and a * (e - 1) + c <= 64 * 2^56 + 2^61 < 2^63 only behind e <= 2^56 and c <= 2^61 (down: behind
-- 0 <= e <= x <= 2^56). The shift is then of a number >= 0.
--
-- VEC-LOOP (Firmiana.Mono.VecLoop): after the terms of x, `f >= 0 && f <= x` for each follower f of the claim (its tests then have the
-- bound of x's tests); for a test whose index is a counter by 0 or 1 g, in place of its bound: `g >= 0 && g <= 2^56` (once for g) and
-- `g + (e - x) <= length v` (0 <= x < e <= 2^56 is tested before, so e - x and the sum cannot overflow).
--
-- GG-1 (Firmiana.Mono.QueryBound): last, `0 <= a && 2^56 >= a` for each fact a of the claim, then `length v > sup` for each bound test
-- (written so, the tests of firmiana-tests/strideguard tell these terms from the others). Behind the facts no part of sup wraps
-- (QueryBound.symOk); its division and shift are the program's own functions.
--
-- The names (`rg_fast`) are those of Firmiana.Mono.CGen.RangeGuard, which writes the branch: a loop has one guard or the other.


import qualified Data.List as List

import Firmiana.Mono.CGen.CText (functionName, localName)
import Firmiana.Mono.Ir
import Firmiana.Mono.QueryBound (symC)


fastComment :: MDef -> String
fastComment d = "/* stride guard: " ++ functionName d ++ " without the bounds tests that the condition has made */"


entryTest :: MDef -> StrideClaim -> [String]
entryTest d u =
  [ "int64_t " ++ offsetName i ++ " = " ++ offsetSum o ++ ";" | (i, o) <- numbered ]
  ++ [ "int rg_fast = " ++ List.intercalate " && " (range ++ follow ++ concat [ [ offsetName i ++ " >= 0", offsetName i ++ " <= " ++ int maxOffset ] | (i, _) <- numbered ]
                                                    ++ creep ++ List.nub (map inRange (filter (not . creeping) (sgTests u)))
                                                    ++ facts ++ List.nub (map bounded (sgBounds u))) ++ ";" ]
  where
    param i = localName (fst (mdParams d !! i))
    term t = case t of { StrideLit n -> int n; StrideParam i -> param i }
    x = param (sgCounter u)
    end = term (sgEnd u)
    range
      | sgUp u = [ x ++ " >= 0", x ++ " < " ++ end, end ++ " <= " ++ int maxCounter ]
                 ++ concat [ [ param i ++ " > 0", param i ++ " <= " ++ int maxStep ] | StrideParam i <- [sgStep u] ]
      | otherwise = [ end ++ " >= 0", x ++ " >= " ++ end, x ++ " <= " ++ int maxCounter ]

    -- VEC-LOOP R2 and R3
    follow = concat [ [ param f ++ " >= 0", param f ++ " <= " ++ x ] | f <- sgFollowers u ]
    creeping t = siBase t `elem` sgCreepers u
    creep = concat [ [ param g ++ " >= 0", param g ++ " <= " ++ int maxCounter ] | g <- sgCreepers u ]
            ++ [ "(" ++ param (siBase t) ++ " + (" ++ end ++ " - " ++ x ++ ")) <= FMN_VECTOR_LEN(" ++ param (siVec t) ++ ")" | t <- sgTests u, creeping t ]

    -- GG-1
    atomC a = case a of { BoundParam i -> param i; BoundField p j -> "(" ++ param p ++ ").f" ++ show j }
    vecC v = case v of { BVecParam i -> param i; BVecField p j -> "(" ++ param p ++ ").f" ++ show j }
    facts = concat [ [ "0 <= " ++ atomC a, int maxCounter ++ " >= " ++ atomC a ] | a <- sgFacts u ]
    bounded t = "FMN_VECTOR_LEN(" ++ vecC (btVec t) ++ ") > " ++ symC atomC (btSup t)

    -- the offsets with a parameter in them, each once
    offsets = List.nub [ (siOffsets t, siConst t) | t <- sgTests u, not (null (siOffsets t)) ]
    numbered = zip [0 :: Int ..] offsets
    offsetName i = "rg_c" ++ show i
    offsetSum (ps, c) = List.foldl' plus (int c) (map factor ps)
    plus a b = if a == int 0 then b else "FMN_ADD64(" ++ a ++ ", " ++ b ++ ")"
    factor (i, n) = if n == 1 then param i else "FMN_MUL64(" ++ int n ++ ", " ++ param i ++ ")"

    -- the greatest index of a test
    inRange t =
      let far = if sgUp u then "(" ++ end ++ " - 1)" else x
          scaled = if siScale t == 1 then far else int (siScale t) ++ " * " ++ far
          moved = case lookup (siOffsets t, siConst t) (map flipped numbered) of
                    Just i -> scaled ++ " + " ++ offsetName i
                    Nothing -> if siConst t == 0 then scaled else scaled ++ " + " ++ int (siConst t)
          index = if siShift t == 0 then "(" ++ moved ++ ")" else "((" ++ moved ++ ") >> " ++ show (siShift t) ++ ")"
      in index ++ " < FMN_VECTOR_LEN(" ++ param (siVec t) ++ ")"
    flipped (i, o) = (o, i)

    int :: Integer -> String
    int n
      | n == negate (2 ^ (63 :: Int)) = "INT64_MIN"
      | n < 0 = "(-INT64_C(" ++ show (negate n) ++ "))"
      | otherwise = "INT64_C(" ++ show n ++ ")"


maxCounter, maxStep, maxOffset :: Integer
maxCounter = 2 ^ (56 :: Int)
maxStep = 2 ^ (62 :: Int)
maxOffset = 2 ^ (61 :: Int)
