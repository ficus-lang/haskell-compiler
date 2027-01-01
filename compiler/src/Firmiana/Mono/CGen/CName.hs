-- | (FIX-FIELDS) the part of a C identifier that is made from a name of the program.
--
-- Elm takes every letter of Unicode in a name; a C compiler does not: with -std=c99 clang (so every WebAssembly build) refuses `v_𝑥` and
-- `v_ꙋ`, gcc -pedantic too. So C names are ASCII. A name that is ASCII is used as it is.
module Firmiana.Mono.CGen.CName
  ( localPart
  , clonePart
  )
  where


import Data.Char (isAlphaNum, ord)
import Numeric (showHex)


-- | the C name of a local variable. Two names never give one C name here (two parameters have only this to tell them apart): an ASCII name
-- is `v_<name>`; another one starts with `vu_`, where `_` is `__` and any character but an ASCII letter or digit `_<hexadecimal>_`.
localPart :: String -> String
localPart n
  | all (< '\x80') n = "v_" ++ map plain n
  | otherwise = "vu_" ++ concatMap inFull n
  where
    inFull c
      | c == '_' = "__"
      | c < '\x80' && isAlphaNum c = [c]
      | otherwise = escape c


-- | the end of a clone's C name, `f12_<name>`: the number tells the clones apart, the name is for the reader
clonePart :: String -> String
clonePart = concatMap letter


letter :: Char -> String
letter c = if c < '\x80' then [plain c] else escape c


escape :: Char -> String
escape c = "_" ++ showHex (ord c) "_"


plain :: Char -> Char
plain c = if isAlphaNum c then c else '_'
