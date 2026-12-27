{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Eval.Real
  ( add
  , sub
  , mul
  , divide
  , neg
  , squareRoot
  , eqF
  , compareF
  , ltF
  , leF
  , gtF
  , geF
  , roundI
  , floorI
  , ceilingI
  , truncateI
  , ofInt
  , nanF
  , infiniteF
  , piF
  , eF
  )
  where


-- Firmiana H22-3 (docs/H22-DESIGN.md section 2.1): the Float kernels that are exact to the bit, as runtime/fmn_num.h computes them:
-- + - * / sqrt, comparison and conversion. GHC's code generator fuses no operations. The transcendental functions (the runtime's
-- fdlibm) and the text of a Float are not here.
--
-- A KERNEL module: t5 does not translate it (firmiana-tools/t5/app/Main.hs, isKernel). Its twin
-- firmiana-tools/t5/kernel/Compiler/Firmiana/Mono/Eval/Real.fmn gives the same functions with the runtime's own operations: keep the
-- two in step.


add :: Double -> Double -> Double
add a b = a + b


sub :: Double -> Double -> Double
sub a b = a - b


mul :: Double -> Double -> Double
mul a b = a * b


divide :: Double -> Double -> Double
divide a b = a / b


neg :: Double -> Double
neg a = negate a


squareRoot :: Double -> Double
squareRoot a = sqrt a


-- | C's `==`: -0.0 is 0.0, a NaN is nothing
eqF :: Double -> Double -> Bool
eqF a b = a == b


-- | fmn_f_cmp: -1, 0, 1; a NaN gives 1, as Elm's kernel does
compareF :: Double -> Double -> Int
compareF a b = if a == b then 0 else if a < b then -1 else 1


-- | fmn_f_lt, fmn_f_le, fmn_f_gt, fmn_f_ge: with a NaN, `>` and `>=` are True
ltF, leF, gtF, geF :: Double -> Double -> Bool
ltF a b = a < b
leF a b = a < b || a == b
gtF a b = not (a < b || a == b)
geF a b = not (a < b)


-- | fmn_f2i: NaN gives 0, a value out of range saturates, the others are cut toward zero
saturate :: Double -> Int
saturate d
  | isNaN d = 0
  | d >= 9223372036854775808.0 = maxBound
  | d <= -9223372036854775808.0 = minBound
  | otherwise = truncate d


-- | C's floor as a Double: from 2^52 on every Double is whole (and so are the infinities here)
floorD :: Double -> Double
floorD x
  | isNaN x || abs x >= 4503599627370496.0 = x
  | otherwise = fromIntegral (floor x :: Int)


-- | fmn_round: JavaScript's Math.round, ties toward positive infinity
roundI :: Double -> Int
roundI x =
  let f = floorD x
  in saturate (if x - f >= 0.5 then f + 1.0 else f)


floorI, ceilingI, truncateI :: Double -> Int
floorI x = saturate (floorD x)
ceilingI x = saturate (negate (floorD (negate x)))
truncateI x = saturate x


ofInt :: Int -> Double
ofInt n = fromIntegral n


nanF, infiniteF :: Double -> Bool
nanF x = isNaN x
infiniteF x = isInfinite x


-- | the constants as the C generator writes them (Firmiana.Mono.CGen.Expr)
piF, eF :: Double
piF = 3.141592653589793
eF = 2.718281828459045
