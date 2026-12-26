{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.QueryBound
  ( queryBoundEnabled
  , udivEnabled
  , Range(..)
  , atomRange
  , litRange
  , kernelRange
  , narrowed
  , unsignedKernel
  , symOk
  , symC
  , maxAtom
  )
  where


-- GG-1 (docs/notes/GG-1.md): the range of an Int value in a turn of a plain tail loop, as numbers and as an expression of the values that
-- the loop passes on unchanged (`BoundAtom`). Firmiana.Mono.StrideGuardCheck follows the names of the body and its helpers and calls the
-- rules here for each kernel; what it proves with them it writes into the claim, and its check proves it again from the body.
--
-- A Range r of a value v says: lo <= v <= hi, and inf <= v <= sup where inf and sup are evaluated at the values of the atoms at the entry,
-- under the facts 0 <= a <= 2^56 for every atom a in `rNeeds` (the entry condition of the loop has them). The atoms are the same in every
-- turn, so the bounds hold in every turn. Every number and every part of inf and sup is below 2^62 in magnitude (`symOk`), so no
-- operation of the program on such values wraps, and the C of inf and sup computes them exactly.
--
--   * Int `+`, `-`, `*` by a literal, `negate`, `//` by a literal above 0 (truncation is monotone), Bitwise64.shiftRightBy a literal
--     (floor, monotone);
--   * `remainderBy c x` with c > 0 and x >= 0: [0, c - 1]; `modBy c x` with c > 0: [0, c - 1]; `Bitwise64.and` with a value >= 0:
--     [0, its hi] (bit 63 is 0 and no bit is added); `shiftRightZfBy k` (k in 1..63) of a value that may be negative: [0, 2^(64-k) - 1];
--   * Word8, Word16, Word32 `toInt`: [0, 2^n - 1]; Int8, Int16, Int32 `toInt`: their range;
--   * Word64 values only in [0, 2^63): there the bits mean the same number as an Int. `fromInt` of x >= 0 is x; `toInt` of such a value
--     is the value; `Word64.//` (0 for a divisor 0) of a dividend in [0, hi] is in [0, hi].
--
-- Rule 4 (queries): a bounds test `0 <= i && i < length v` goes when i has lo >= 0 and v is the same vector, or one of the same length,
-- in every turn: the entry condition has sup < length v. Rule 2 (unsigned division): `x // c`, `remainderBy c x` and `modBy c x` with a
-- literal c > 0 and lo of x >= 0 become the Word64 kernels, which for such x give the same numbers without the sign corrections.
--
-- FIRMIANA_NO_QUERYBOUND=1: no bound test; FIRMIANA_NO_UDIV=1: no unsigned division. With both the claims and the C are those of VEC-LOOP.


import Data.Bits (shiftR)
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import qualified Firmiana.Mono.Sized as Sized


queryBoundEnabled :: () -> Bool
queryBoundEnabled () =
  production () && queryBoundEnabledEnv


{-# NOINLINE queryBoundEnabledEnv #-}
queryBoundEnabledEnv :: Bool
queryBoundEnabledEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_QUERYBOUND"))


udivEnabled :: () -> Bool
udivEnabled () =
  production () && udivEnabledEnv


{-# NOINLINE udivEnabledEnv #-}
udivEnabledEnv :: Bool
udivEnabledEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_UDIV"))


-- `rLoose`: sup stands on a division whose divisor may be 0 or 1 (the dividend's own sup): true, but far above what the program reads
-- (Gourdon's aLoop divides by a prime), so its condition would fail and take F away; a bound test does not use such a range
data Range = Range { rLo :: Integer, rHi :: Integer, rInf :: BoundSym, rSup :: BoundSym, rNeeds :: Set.Set BoundAtom, rLoose :: Bool }
  deriving (Eq, Show)


-- | the greatest value of an atom that the entry condition allows
maxAtom :: Integer
maxAtom = 2 ^ (56 :: Int)


far :: Integer
far = 2 ^ (62 :: Int)


-- a range whose numbers and bounds are all far inside Int
range :: Integer -> Integer -> BoundSym -> BoundSym -> Set.Set BoundAtom -> Maybe Range
range lo hi inf sup needs
  | lo <= hi && inside lo && inside hi && symOk inf && symOk sup = Just (Range lo hi inf sup needs False)
  | otherwise = Nothing
  where inside n = abs n < far


lit :: Integer -> Maybe Range
lit n = range n n (SymLit n) (SymLit n) Set.empty


litRange :: Integer -> Maybe Range
litRange = lit


-- | an atom: in [0, 2^56] under its fact
atomRange :: BoundAtom -> Range
atomRange a = Range 0 maxAtom (SymAtom a) (SymAtom a) (Set.singleton a) False


-- | the numbers that a bound expression can have under the facts
symRange :: BoundSym -> (Integer, Integer)
symRange s =
  case s of
    SymLit n -> (n, n)
    SymAtom _ -> (0, maxAtom)
    SymAdd a b -> let { (l1, h1) = symRange a; (l2, h2) = symRange b } in (l1 + l2, h1 + h2)
    SymSub a b -> let { (l1, h1) = symRange a; (l2, h2) = symRange b } in (l1 - h2, h1 - l2)
    SymMul n a -> let (l, h) = symRange a in if n >= 0 then (n * l, n * h) else (n * h, n * l)
    SymQuot a c -> let (l, h) = symRange a in (quot l c, quot h c)
    SymShr a k -> let (l, h) = symRange a in (shiftR l (fromIntegral k), shiftR h (fromIntegral k))


-- | every part of the expression is far inside Int, and its divisors and shifts are ones the C can write
symOk :: BoundSym -> Bool
symOk s =
  let (l, h) = symRange s
      parts = case s of
                SymAdd a b -> symOk a && symOk b
                SymSub a b -> symOk a && symOk b
                SymMul n a -> abs n < far && symOk a
                SymQuot a c -> c > 0 && c < far && symOk a
                SymShr a k -> k >= 0 && k <= 63 && symOk a
                _ -> True
  in abs l < far && abs h < far && parts


-- | the C of a bound expression: `atom` writes an atom. No part wraps (symOk); the division and the shift are the program's own
symC :: (BoundAtom -> String) -> BoundSym -> String
symC atom s =
  case s of
    SymLit n -> if n < 0 then "(-INT64_C(" ++ show (negate n) ++ "))" else "INT64_C(" ++ show n ++ ")"
    SymAtom a -> atom a
    SymAdd a b -> "(" ++ go a ++ " + " ++ go b ++ ")"
    SymSub a b -> "(" ++ go a ++ " - " ++ go b ++ ")"
    SymMul n a -> "(" ++ go (SymLit n) ++ " * " ++ go a ++ ")"
    SymQuot a c -> "fmn_idiv(" ++ go a ++ ", " ++ go (SymLit c) ++ ")"
    SymShr a k -> "fmn_bw64_shr(" ++ go (SymLit k) ++ ", " ++ go a ++ ")"
  where go = symC atom


kernelOf :: MExpr -> Maybe (String, [MExpr])
kernelOf e =
  case mNode e of
    MCall (MExpr _ (MKernel k _)) args -> Just (k, args)
    _ -> Nothing


intKey :: MExpr -> Bool
intKey e =
  case mNode e of
    MCall (MExpr _ (MKernel _ key)) _ -> key == Key [ByType (TyCon "elm/core:Basics.Int" [])]
    _ -> False


literalOf :: MExpr -> Maybe Integer
literalOf e = case mNode e of { MLit (LInt n) | mRep e == CI64 -> Just n; _ -> Nothing }


-- | the range of a kernel call, from the ranges of its arguments (`go`)
kernelRange :: (MExpr -> Maybe Range) -> MExpr -> Maybe Range
kernelRange go e =
  case kernelRange1 go e of
    Just r | not (rLoose r), any rLoose [ x | Just (_, args) <- [kernelOf e], a <- args, Just x <- [go a] ] -> Just r { rLoose = True }
    r -> r


kernelRange1 :: (MExpr -> Maybe Range) -> MExpr -> Maybe Range
kernelRange1 go e =
  case kernelOf e of
    Just (k, args) ->
      case (k, args) of
        ("elm/core:Basics.add", [a, b]) | intKey e -> do { x <- go a; y <- go b; plus x y }
        ("elm/core:Basics.sub", [a, b]) | intKey e -> do { x <- go a; y <- go b; minus x y }
        ("elm/core:Basics.mul", [a, b]) | intKey e ->
          case (literalOf a, literalOf b) of
            (Just n, _) -> go b >>= times n
            (_, Just n) -> go a >>= times n
            _ -> Nothing
        ("elm/core:Basics.negate", [a]) | intKey e -> go a >>= times (-1)
        ("elm/core:Basics.idiv", [a, b]) | Just c <- literalOf b, c > 0 ->
          do  x <- go a
              range (quot (rLo x) c) (quot (rHi x) c) (SymQuot (rInf x) c) (SymQuot (rSup x) c) (rNeeds x)
        ("elm/core:Basics.remainderBy", [m, a]) | Just c <- literalOf m, c > 0 ->
          case go a of
            Just x | rLo x >= 0 -> let top = min (rHi x) (c - 1) in range 0 top (SymLit 0) (SymLit top) (rNeeds x)
            _ -> range (1 - c) (c - 1) (SymLit (1 - c)) (SymLit (c - 1)) Set.empty
        ("elm/core:Basics.modBy", [m, _]) | Just c <- literalOf m, c > 0 -> range 0 (c - 1) (SymLit 0) (SymLit (c - 1)) Set.empty
        ("elm/core:Bitwise64.and", [a, b]) ->
          case [ x | Just x <- [go a, go b], rLo x >= 0 ] of
            xs@(_ : _) -> let x = foldr1 (\p q -> if rHi p <= rHi q then p else q) xs in range 0 (rHi x) (SymLit 0) (rSup x) (rNeeds x)
            [] -> Nothing
        ("elm/core:Bitwise64.shiftRightBy", [kx, a]) | Just n <- literalOf kx, n >= 0, n <= 63 ->
          do  x <- go a
              range (shiftR (rLo x) (fromIntegral n)) (shiftR (rHi x) (fromIntegral n)) (SymShr (rInf x) n) (SymShr (rSup x) n) (rNeeds x)
        ("elm/core:Bitwise64.shiftRightZfBy", [kx, a]) | Just n <- literalOf kx, n >= 1, n <= 63 ->
          case go a of
            Just x | rLo x >= 0 -> range (shiftR (rLo x) (fromIntegral n)) (shiftR (rHi x) (fromIntegral n)) (SymShr (rInf x) n) (SymShr (rSup x) n) (rNeeds x)
            _ -> let top = 2 ^ (64 - fromIntegral n :: Int) - 1 in range 0 top (SymLit 0) (SymLit top) Set.empty
        _ | Just (s, op) <- Sized.parseKernelId k, not (Sized.isFloat s) -> sizedRange s op args
        _ -> Nothing
    Nothing -> Nothing
  where
    sizedRange s op args =
      case (op, args) of
        ("toInt", [_]) | Sized.bitsOf s < 64 ->
          let n = Sized.bitsOf s
              (lo, hi) = if Sized.isSigned s then (negate (2 ^ (n - 1)), 2 ^ (n - 1) - 1) else (0, 2 ^ n - 1)
          in range lo hi (SymLit lo) (SymLit hi) Set.empty
        _ | Sized.bitsOf s == 64, not (Sized.isSigned s) ->
          case (op, args) of
            ("fromInt", [a]) -> go a >>= word
            ("toInt", [a]) -> go a >>= word
            -- a divisor >= 1: at most the dividend's sup over the divisor's lo; else (0 gives 0, 1 the dividend) the dividend's sup, loose
            ("idiv", [a, b]) ->
              do  x <- go a >>= word
                  case go b >>= word of
                    Just y | rLo y >= 1 -> range 0 (quot (rHi x) (rLo y)) (SymLit 0) (SymQuot (rSup x) (rLo y)) (Set.union (rNeeds x) (rNeeds y))
                    _ -> fmap (\r -> r { rLoose = True }) (range 0 (rHi x) (SymLit 0) (rSup x) (rNeeds x))
            _ -> Nothing
        _ -> Nothing
    -- a Word64 value in [0, 2^63): the bits are the same number as an Int
    word x = if rLo x >= 0 then Just x else Nothing
    plus x y = range (rLo x + rLo y) (rHi x + rHi y) (SymAdd (rInf x) (rInf y)) (SymAdd (rSup x) (rSup y)) (Set.union (rNeeds x) (rNeeds y))
    minus x y = range (rLo x - rHi y) (rHi x - rLo y) (SymSub (rInf x) (rSup y)) (SymSub (rSup x) (rInf y)) (Set.union (rNeeds x) (rNeeds y))
    times n x
      | n >= 0 = range (n * rLo x) (n * rHi x) (SymMul n (rInf x)) (SymMul n (rSup x)) (rNeeds x)
      | otherwise = range (n * rHi x) (n * rLo x) (SymMul n (rSup x)) (SymMul n (rInf x)) (rNeeds x)


-- | the names whose range a condition narrows when it is `held` (True) or not: `x < k`, `x <= k`, `x > k`, `x >= k` with a literal k,
-- either way round
narrowed :: (String -> Maybe Range) -> Bool -> MExpr -> [(String, Range)]
narrowed rangeOfName held c =
  case kernelOf c of
    Just (k, [a, b]) | intKey c, Just op <- lookup k ops ->
      case (mNode a, literalOf b, literalOf a, mNode b) of
        (MLocal n, Just m, _, _) -> on n op m
        (_, _, Just m, MLocal n) -> on n (flipOp op) m
        _ -> []
    _ -> []
  where
    ops = [ ("elm/core:Basics." ++ o, o) | o <- ["lt", "le", "gt", "ge"] ]
    flipOp op = case op of { "lt" -> "gt"; "le" -> "ge"; "gt" -> "lt"; _ -> "le" }
    -- x op m held: the least and the greatest value of x it allows
    on n op m =
      case rangeOfName n of
        Nothing -> []
        Just r ->
          let (lo, hi) = case (op, held) of
                           ("lt", True) -> (Nothing, Just (m - 1)); ("lt", False) -> (Just m, Nothing)
                           ("le", True) -> (Nothing, Just m); ("le", False) -> (Just (m + 1), Nothing)
                           ("gt", True) -> (Just (m + 1), Nothing); ("gt", False) -> (Nothing, Just m)
                           (_, True) -> (Just m, Nothing); (_, False) -> (Nothing, Just (m - 1))
              r1 = case lo of { Just l | l > rLo r, l <= rHi r -> r { rLo = l, rInf = SymLit l }; _ -> r }
              r2 = case hi of { Just h | h < rHi r1, h >= rLo r1 -> r1 { rHi = h, rSup = SymLit h }; _ -> r1 }
          in [ (n, r2) | r2 /= r ]


-- | rule 2: the Word64 kernel in place of `//`, `remainderBy` or `modBy` by a literal above 0 of a value >= 0, and the facts it stands on
unsignedKernel :: (MExpr -> Maybe Range) -> MExpr -> Maybe (String, Set.Set BoundAtom)
unsignedKernel go e =
  case kernelOf e of
    Just ("elm/core:Basics.idiv", [a, b]) | Just c <- literalOf b, c > 0, Just x <- go a, rLo x >= 0 -> Just (u64 "idiv", rNeeds x)
    Just ("elm/core:Basics.remainderBy", [m, a]) | Just c <- literalOf m, c > 0, Just x <- go a, rLo x >= 0 -> Just (u64 "rem", rNeeds x)
    Just ("elm/core:Basics.modBy", [m, a]) | Just c <- literalOf m, c > 0, Just x <- go a, rLo x >= 0 -> Just (u64 "mod", rNeeds x)
    _ -> Nothing
  where u64 = Sized.kernelId Sized.U64
