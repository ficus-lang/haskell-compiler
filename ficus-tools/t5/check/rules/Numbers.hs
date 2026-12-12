module Numbers (numbers, texts) where

-- R14: numbers by their type.

import Data.Bits
import Data.Int (Int8, Int16, Int32, Int64)
import Data.Word (Word8, Word16, Word32, Word64)
import Numeric (showHex)


samples, divisors :: [Int]
samples = [17, -17, 0, 8, -8, 1, -1, 9223372036854775807]
divisors = [5, -5, 1, 3]

small :: [Int]
small = [0, 1, 127, 128, 200, 255, 256, 65535, 65536, 70000, -1, -129, 4294967296, 4294967295, -9223372036854775807]

every :: (Int -> Int -> Int) -> [Int]
every f = [ f a b | a <- samples, b <- divisors ]

numbers :: [[Int]]
numbers =
  [ every div, every mod, every quot, every rem
  , concat [ [q, r, q2, r2] | a <- samples, b <- divisors, let { (q, r) = divMod a b; (q2, r2) = quotRem a b } ]
  , [ a `div` 4 | a <- samples ], [ a `mod` 4 | a <- samples ], [ a `quot` 4 | a <- samples ], [ a `rem` 4 | a <- samples ]
  , [2 ^ (10 :: Int), 3 ^ (0 :: Int), (-2) ^ (63 :: Int), 7 ^ (30 :: Int)]
  , [ a .&. b | a <- samples, b <- divisors ], [ a .|. b | a <- samples, b <- divisors ], [ xor a b | a <- samples, b <- divisors ], map complement samples
  , [ shiftL a n | a <- samples, n <- [0, 1, 63, 64, 100] ], [ shiftR a n | a <- samples, n <- [0, 1, 63, 64, 100] ]
  , [ shiftR a 3 + shiftL a 2 + unsafeShiftR a 1 | a <- samples ]
  , [ popCount a | a <- samples ], [ if testBit a 3 then 1 else 0 | a <- samples, a /= 100 ]
  , [minBound, maxBound, fromIntegral (maxBound :: Word16), fromIntegral (minBound :: Int32), fromIntegral (maxBound :: Word64), fromEnum (maxBound :: Char)]
  , [ fromIntegral (fromIntegral n :: Word8) | n <- small ], [ fromIntegral (fromIntegral n :: Int8) | n <- small ]
  , [ fromIntegral (fromIntegral n :: Word16) | n <- small ], [ fromIntegral (fromIntegral n :: Int16) | n <- small ]
  , [ fromIntegral (fromIntegral n :: Word32) | n <- small ], [ fromIntegral (fromIntegral n :: Int32) | n <- small ]
  , [ fromIntegral (fromIntegral n :: Word64) | n <- small ], [ fromIntegral (fromIntegral n :: Int64) | n <- small ]
  , [ fromIntegral (fromIntegral (fromIntegral n :: Int8) :: Word16) | n <- small ]
  , [ fromInteger (toInteger n * 3 - 1) | n <- samples ]
  , [ fromIntegral (toInteger (fromIntegral n :: Word64) `mod` 1000003) | n <- small ]
  , map fromIntegral [1 .. fromIntegral (length samples) :: Word16]
  ]

bytes :: Word8 -> Word8 -> [Word8]
bytes a b = [a + b, a - b, a * b, a .&. b, a .|. b, xor a b, complement a, shiftL a 3, shiftR a 3, a `div` 7, a `mod` 7, quot a 7, rem a 7, shiftL a (fromIntegral b), shiftR a (fromIntegral b)]

words' :: Word64 -> Word64 -> [Word64]
words' a b = [a + b, a - b, a * b, a .&. b, a .|. b, xor a b, complement a, shiftL a 3, shiftR a 3, a `div` 7, a `mod` 7, shiftL a (fromIntegral b), shiftR a (fromIntegral b)]

big :: Integer
big = 2 ^ (70 :: Int) + 12345678901234567890123

isBig :: Integer -> String
isBig n =
  case n of
    0 -> "zero"
    -3 -> "minus three"
    18446744073709551616 -> "two to the 64"
    _ | n < 0 -> "negative"
      | otherwise -> "other"

texts :: [String]
texts =
  [ show (concat [ bytes a b | a <- [0, 1, 100, 255], b <- [1, 7, 8, 200] ])
  , show (concat [ words' a b | a <- [0, 1, 18446744073709551615, 9223372036854775808], b <- [1, 7, 64, 200] ])
  , show (big, negate big, abs (negate big), big * big, big - big, big `div` 1000, big `mod` 1000, negate big `divMod` 1000, negate big `quotRem` 1000)
  , show (quot (negate big) 7, rem (negate big) 7, div big (-7), mod big (-7), even big, odd big)
  , show (big > 5, big == big, compare big (big + 1), max big 3, 0 - 3 :: Integer, sum [big, 1, 2], big .&. 0xFF)
  , show (map isBig [0, -3, 18446744073709551616, -4, 4], fromInteger big :: Int, fromInteger (negate big) :: Int, fromInteger big :: Word8)
  , show (toInteger (maxBound :: Int) + 1, toInteger (minBound :: Int), toInteger (maxBound :: Word64), fromInteger 255 :: Word8)
  , show (fromIntegral (7 :: Int) / 2 :: Double, fromIntegral (maxBound :: Word64) :: Double, fromIntegral (200 :: Word8) + 0.5 :: Double, fromInteger big :: Double)
  , show (even (4 :: Int), odd (-3 :: Int), even (-3 :: Int))
  , showHex (255 :: Int) "!" ++ showHex (0 :: Int) "" ++ showHex (0x1F600 :: Int) ""
  , show (map (fromIntegral :: Int -> Word8) [1, 256, 511], map toInteger [1 :: Int, 2])
  , show (logBase 2 (1024 :: Double), isNaN (0 / 0 :: Double), isInfinite (1 / 0 :: Double))
  ]
