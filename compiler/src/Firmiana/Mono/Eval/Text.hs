{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Eval.Text
  ( units
  , slice
  , join
  , split
  , splitWords
  , splitLines
  , indexes
  , contains
  , startsWith
  , endsWith
  , reverseText
  , trimBoth
  , trimStart
  , trimEnd
  , toIntText
  , upperAscii
  , lowerAscii
  , upperCode
  , lowerCode
  , codes
  , ofCodes
  , consCode
  , orderText
  )
  where


-- Firmiana H22-3 (docs/H22-DESIGN.md section 2.1): the String and Char kernels as runtime/fmn_ustring.h and fmn_string.h compute
-- them. A String here is its characters (code points); POSITIONS AND LENGTHS COUNT UTF-16 UNITS, as Elm does: a character above
-- U+FFFF is two. Not here: the case mapping of a letter outside ASCII (the runtime has tables of its own), String.fromFloat and
-- String.toFloat.
--
-- A KERNEL module: t5 does not translate it (firmiana-tools/t5/app/Main.hs, isKernel). Its twin
-- firmiana-tools/t5/kernel/Compiler/Firmiana/Mono/Eval/Text.fmn gives the same functions on the String kernels themselves: keep the
-- two in step.


import qualified Data.List as List


width :: Char -> Int
width c = if c > '\xFFFF' then 2 else 1


units :: String -> Int
units s = List.foldl' (\n c -> n + width c) 0 s


-- | fmn_us_slice: JavaScript's rule on indices in units (negative: from the end; both clamped); a half of a character becomes
-- U+FFFD, one unit as the half was
slice :: Int -> Int -> String -> String
slice from0 to0 s =
  let n = units s
      clamp i = if i < 0 then max 0 (i + n) else min i n
      from = clamp from0
      to = clamp to0
      go _ [] = []
      go at (c : rest)
        | at >= to = []
        | at + width c <= from = go (at + width c) rest
        | at >= from && at + width c <= to = c : go (at + width c) rest
        | otherwise = '\xFFFD' : go (at + width c) rest       -- one unit of the two is inside
  in if from >= to then [] else go 0 s


join :: String -> [String] -> String
join sep pieces = List.intercalate sep pieces


-- | fmn_us_split: an empty separator gives the characters (the empty string gives none)
split :: String -> String -> [String]
split sep s =
  if null sep then map (\c -> [c]) s else go [] s
  where
    go acc rest =
      case List.stripPrefix sep rest of
        Just after -> reverse acc : go [] after
        Nothing ->
          case rest of
            c : more -> go (c : acc) more
            [] -> [reverse acc]


-- | the white space of fmn_us_ws (decision L13)
white :: Char -> Bool
white ch =
  let c = fromEnum ch
  in (c >= 9 && c <= 13) || c == 32 || c == 0xA0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200A) || c == 0x2028 || c == 0x2029
     || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF


-- | fmn_us_words: Elm's str.trim().split(/\s+/g), so the words of a blank string are [""]
splitWords :: String -> [String]
splitWords s =
  let go t =
        case dropWhile white t of
          [] -> []
          t' -> let (w, rest) = break white t' in w : go rest
      ws = go s
  in if null ws then [""] else ws


-- | fmn_us_lines: split at \r\n, \r or \n
splitLines :: String -> [String]
splitLines = go []
  where
    go acc rest =
      case rest of
        '\r' : '\n' : more -> reverse acc : go [] more
        '\r' : more -> reverse acc : go [] more
        '\n' : more -> reverse acc : go [] more
        c : more -> go (c : acc) more
        [] -> [reverse acc]


-- | fmn_us_indexes: the matches from the left without overlap, in units; an empty pattern has none
indexes :: String -> String -> [Int]
indexes sub s =
  if null sub then [] else go 0 s
  where
    go at rest =
      case List.stripPrefix sub rest of
        Just after -> at : go (at + units sub) after
        Nothing ->
          case rest of
            c : more -> go (at + width c) more
            [] -> []


contains, startsWith, endsWith :: String -> String -> Bool
contains sub s = List.isInfixOf sub s
startsWith sub s = List.isPrefixOf sub s
endsWith sub s = List.isSuffixOf sub s


reverseText :: String -> String
reverseText s = reverse s


trimStart, trimEnd, trimBoth :: String -> String
trimStart s = dropWhile white s
trimEnd s = List.dropWhileEnd white s
trimBoth s = trimEnd (trimStart s)


-- | fmn_us_to_int: an optional + or -, then ASCII digits only; what does not fit 64 bits is Nothing
toIntText :: String -> Maybe Int
toIntText s =
  let (negative, digits) =
        case s of
          '-' : r -> (True, r)
          '+' : r -> (False, r)
          _ -> (False, s)
      limit = if negative then 9223372036854775808 else 9223372036854775807 :: Integer
      go total ds =
        case ds of
          [] -> Just total
          d : more
            | d >= '0' && d <= '9' ->
                let t = total * 10 + toInteger (fromEnum d - 48)
                in if t > limit then Nothing else go t more
            | otherwise -> Nothing
  in if null digits
       then Nothing
       else fmap (\t -> fromInteger (if negative then negate t else t)) (go 0 digits)


-- | String.toUpper and String.toLower of a text of ASCII; Nothing for another (stuck)
upperAscii, lowerAscii :: String -> Maybe String
upperAscii s = if all (< '\x80') s then Just (map (\c -> if c >= 'a' && c <= 'z' then toEnum (fromEnum c - 32) else c) s) else Nothing
lowerAscii s = if all (< '\x80') s then Just (map (\c -> if c >= 'A' && c <= 'Z' then toEnum (fromEnum c + 32) else c) s) else Nothing


-- | Char.toUpper and Char.toLower of an ASCII code; Nothing for another
upperCode, lowerCode :: Int -> Maybe Int
upperCode c = if c >= 128 then Nothing else Just (if c >= 97 && c <= 122 then c - 32 else c)
lowerCode c = if c >= 128 then Nothing else Just (if c >= 65 && c <= 90 then c + 32 else c)


-- | the characters of a text as code points, and the text of code points
codes :: String -> [Int]
codes s = map fromEnum s


ofCodes :: [Int] -> String
ofCodes cs = map toEnum cs


consCode :: Int -> String -> String
consCode c s = toEnum c : s


-- | fmn_str_cmp: by code point, -1, 0 or 1
orderText :: String -> String -> Int
orderText a b =
  case compare a b of
    LT -> -1
    EQ -> 0
    GT -> 1
