{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Unescape
  ( unescape
  )
  where

-- T5-FP: Elm.String holds a string literal as JavaScript source text: `\u0022` for a quote, `\u005C` for a backslash,
-- `\u000A` for a newline, surrogate pairs for code points above 0xFFFF. This gives the characters themselves.
--
-- It works on the pieces between the backslashes, not character by character: in the port a String is not a list, and a
-- recursion over its characters copies the rest at each one and keeps every copy, so that one long literal (the runtime texts
-- that the compiler holds) took more than 10 GB.

import Data.Char (ord)
import qualified Firmiana.TextScan as TextScan


unescape :: String -> String
unescape str =
  case TextScan.splitOn "\\" str of
    first : pieces -> concat (reverse (escapes [first] pieces))
    [] -> ""


-- | `pieces` each follow a backslash; `done` is the text so far, last part first
escapes :: [String] -> [String] -> [String]
escapes done pieces =
  case pieces of
    [] -> done
    piece : more ->
      case piece of
        -- the escaped character is the next backslash, so the text after it is plain; at the end, a lone backslash stays
        "" -> case more of
          next : more' -> escapes (next : "\\" : done) more'
          [] -> "\\" : done
        'u' : a : b : c : d : rest | all isHex [a, b, c, d] ->
          let hi = hexValue [a, b, c, d]
          in case more of
               -- Elm 0.19.3 writes the literal \u{FFFF} as the pair D7FF DFFF (its surrogate arithmetic is off by one at
               -- 0xFFFF): that is the one code point U+FFFF (reported, the JS output of the lexer is not changed)
               ('u' : 'D' : 'F' : 'F' : 'F' : rest2) : more' | rest == "", hi == 0xD7FF -> escapes (rest2 : "\xFFFF" : done) more'
               ('u' : e : f : g : h : rest2) : more'
                 | rest == "", hi >= 0xD800 && hi < 0xDC00, all isHex [e, f, g, h], lo <- hexValue [e, f, g, h], lo >= 0xDC00 && lo < 0xE000 ->
                     escapes (rest2 : [toEnum (0x10000 + (hi - 0xD800) * 0x400 + (lo - 0xDC00))] : done) more'
               _ -> escapes (rest : [toEnum hi] : done) more
        'n' : rest -> escapes (rest : "\n" : done) more
        'r' : rest -> escapes (rest : "\r" : done) more
        't' : rest -> escapes (rest : "\t" : done) more
        c : rest | c `elem` "\"'" -> escapes (rest : [c] : done) more
        _ -> escapes (piece : "\\" : done) more


isHex :: Char -> Bool
isHex c =
  c `elem` "0123456789abcdefABCDEF"


hexValue :: String -> Int
hexValue =
  foldl (\acc c -> acc * 16 + digit c) 0
  where
    digit c
      | c >= '0' && c <= '9' = ord c - 48
      | c >= 'a' && c <= 'f' = ord c - 87
      | otherwise = ord c - 55
