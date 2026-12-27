{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.StableName
  ( stringName
  , helperNumber
  , clashes
  )
  where


-- CS-7 (docs/notes/CS-7.md): the names of what the functions of a program share in C, its string literals and generated helpers. A name
-- is made of the content alone, never of an order, so that functions can be generated apart from each other, in any order.
--
-- The name ends in the 64-bit FNV-1a hash of the content's characters, in decimal: the digest of the C (Firmiana.Mono.CGen.Pieces) reads
-- every number as 0. Two contents with one name would be one C object, so the join of the functions looks for that (`clashes`).


import Data.Bits (shiftR, xor)
import Data.Char (ord)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Word (Word64)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


-- | the C name of a string literal
stringName :: String -> String
stringName text =
  "fmn_slit" ++ helperNumber text


-- | the number of a content
helperNumber :: String -> String
helperNumber text =
  show (if shortOn then hash text `shiftR` 60 else hash text)


hash :: String -> Word64
hash =
  List.foldl' (\h c -> (h `xor` fromIntegral (ord c)) * 1099511628211) 14695981039346656037


{-# NOINLINE shortOn #-}
-- | FIRMIANA_SHORT_NAMES=1 (the test of `clashes`): numbers below 16
shortOn :: Bool
shortOn = unsafePerformIO (fmap (== Just "1") (lookupEnv "FIRMIANA_SHORT_NAMES"))


-- | the names that two of these have, each once
clashes :: [String] -> [String]
clashes names =
  Map.keys (Map.filter (> 1) (Map.fromListWith (+) [ (n, 1 :: Int) | n <- names ]))
