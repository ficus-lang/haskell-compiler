module Chars (numbers, texts) where

-- R15: characters of all scripts; R16: `show` by type.

import Data.Char
import Data.Int (Int8)
import qualified Data.Map as Map
import qualified Data.Set as Set
import Data.Word (Word8, Word64)


-- every character but the surrogates, which a String of Firmiana cannot have

every :: [Int]
every = [0 .. 0xD7FF] ++ [0xE000 .. 0x10FFFF]

check :: (Char -> Int) -> [Int]
check f = [go 0 7 every]
  where
    go n h list =
      case list of
        [] -> h + n * 0
        c : rest -> go (n + 1) ((h * 31 + f (chr c)) `mod` 1000000007) rest

flag :: (Char -> Bool) -> Char -> Int
flag f c = if f c then 1 else 0

numbers :: [[Int]]
numbers =
  [ check (flag isAlpha), check (flag isAlphaNum), check (flag isUpper), check (flag isLower), check (flag isSpace), check (flag isDigit)
  , check (flag isAsciiUpper), check (flag isAsciiLower), check (ord . toUpper), check (ord . toLower)
  , map ord "aZ\233\1234\128512"
  , map digitToInt "09afAF"
  ]

texts :: [String]
texts =
  [ map chr [97, 233, 1234, 128512], map toUpper "stra\223e \233t\233", map intToDigit [0, 9, 10, 15], ['a' .. 'f'], [toEnum 65, succ' 'a']
  , filter isAlpha "a1 \233_\1234", show (maxBound :: Char, minBound :: Char)
  , show 'a' ++ show '\'' ++ show '"' ++ show '\n' ++ show '\DEL' ++ show '\233' ++ show '\\'
  , show "plain", show "q\"uote\\ \t\n\r\a\b\f\v\0", show "\1234\&5 \SO\&H \SOH \233t\233", show "\128512x"
  , show (map chr [0 .. 40])
  , show (Just 3 :: Maybe Int) ++ show (Just (-3) :: Maybe Int) ++ show (Just (Just 'a')) ++ show (Nothing :: Maybe Int)
  , show (Left (-1) :: Either Int (Maybe Int)) ++ show (Right (Just "x") :: Either Int (Maybe String))
  , show [Just 1.5, Just (-2), Nothing, Just (1 / 0)]
  , show [0.1, 1, 10, 0.05, 123456.789, 1234567, 12345678.9, 1.0e-2, 1 / 3, 5.0e-324, 1.7976931348623157e308, -0.0, 100000, 9999999, 10000000 :: Double]
  , show (True, LT, (), -5 :: Int) ++ show [(1 :: Int, 'a')] ++ show (1 :: Int, 2 :: Int, (3 :: Int, 4 :: Int, 5 :: Int, 6 :: Int))
  , show (200 :: Word8, -100 :: Int8, 18446744073709551615 :: Word64, Just (-100 :: Int8), -12345678901234567890123 :: Integer, Just (-1 :: Integer))
  , show (Map.fromList [(1 :: Int, "a"), (2, "b")], Just (Map.fromList [('k', True)]), Set.fromList "hello", [Set.fromList [Just 'a']])
  , concatMap show [1, -2, 3 :: Int]
  ]
  where succ' c = chr (ord c + 1)
