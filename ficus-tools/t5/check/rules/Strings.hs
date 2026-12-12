{-# LANGUAGE ExtendedLiterals, MagicHash, UnboxedTuples #-}
module Strings (numbers, texts) where

-- The rules for String as a list, record patterns that can fail, eta reduced synonyms, tuples of 4 and more, and
-- unboxed numbers.

import qualified Data.List as List
import Data.Word (Word8, Word16, Word64)
import GHC.Exts
import GHC.Word (Word8(..), Word16(..), Word64(..))


-- R15: patterns on a String

vowels :: String -> Int
vowels text =
  case text of
    [] -> 0
    'a' : rest -> 1 + vowels rest
    'e' : 'e' : rest -> 10 + vowels rest
    c : rest | c `elem` "iou" -> 1 + vowels rest
    _ : rest -> vowels rest

command :: String -> Int
command text =
  case text of
    "" -> 0
    "run" -> 1
    'r' : 'u' : _ -> 2
    [_] -> 3
    ['-', c] -> if c == 'x' then 4 else 5
    whole@('-' : rest) | length rest > 3 -> 6 + length whole
    _ -> 7

both :: String -> Maybe Int -> Int
both ('a' : _) (Just 1) = 1
both "b" Nothing = 2
both (_ : c : _) (Just n) | c == 'z' = n
both "" _ = 3
both _ (Just 1) = 4
both _ _ = 5

-- a guard in the middle that hands over to alternatives with variables
breakOn :: String -> String -> Maybe (String, String)
breakOn pat str =
  case str of
    [] -> Nothing
    _ | pat `List.isPrefixOf` str -> Just ("", drop (length pat) str)
    c : rest -> fmap (\(a, b) -> (c : a, b)) (breakOn pat rest)

outline :: Bool -> Either String (Either Int (Int, Int)) -> Int
outline carries e =
  case e of
    Right _ | carries -> 1
    Left message -> length message
    Right (Left n) -> n
    Right (Right (a, b)) -> a * b

outer :: Either Int (Maybe Int) -> Bool -> Int
outer e b =
  case e of
    Right m | b, Just n <- m, n > 3 -> n
    Right (Just n) -> n + 100
    Right Nothing -> 7
    Left n | b -> n
    Left n -> n + 200


shout :: String -> String
shout [] = []
shout (c : cs) = (if c == 'x' then 'X' else c) : shout cs

firstLine :: String -> (String, String)
firstLine = go ""
  where
    go before ('\n' : after) = (reverse before, after)
    go before (c : after) = go (c : before) after
    go before [] = (reverse before, "")


-- R15: functions; positions count code points

pick :: a -> [a] -> Int -> a
pick other list n =
  case drop n list of
    x : _ -> x
    [] -> other

wrapAll :: [a] -> [[a]]
wrapAll = map (: [])

stringNumbers :: [Int]
stringNumbers =
  [ length "a\128512b\233", length (take 2 "\128512\128513c"), length (drop 1 "\128512\128513c"), length ([] :: String)
  , length (filter (/= 'a') "banana"), length (words " two  words\t\n"), length (lines "a\n\nb\n"), length (lines "\n")
  , length (lines ""), foldr (\c n -> if c == 'n' then n * 2 else n + 1) 0 "banana", List.foldl' (\n c -> if c == 'n' then n * 2 else n + 1) 0 "banana"
  , sum [ if c == 'a' then i else 0 | (i, c) <- zip [1 ..] "banana" ]
  ]

stringTexts :: [String]
stringTexts =
  [ shout "fox xx"
  , take 2 "\128512\128513c" ++ "|" ++ drop 2 "\128512\128513c" ++ "|" ++ take 9 "ab" ++ "|" ++ drop 9 "ab"
  , reverse "ab\233\128512" ++ replicate 3 '-' ++ map (\c -> if c == 'b' then 'd' else c) "abab"
  , concat ["x", "yz", ""] ++ concatMap (\n -> replicate n '*') [1, 2] ++ concatMap (\c -> [c, '.']) "abc"
  , unwords (words " two  words ") ++ "/" ++ unlines ["a", "", "b"] ++ List.intercalate "+" (lines "p\n\nq")
  , [ c | c <- "comprehension", c /= 'e', c `notElem` "on" ]
  , [pick '?' "pick" 2, pick '?' "pick" 7] ++ concat (wrapAll "wrap")
  , maybe "no" (++ "!") (List.stripPrefix "pre" "prefix") ++ maybe "no" (++ "!") (List.stripPrefix "fix" "prefix")
  , let (a, b) = firstLine "one\ntwo\nthree" in a ++ "&" ++ b
  , let (a, b) = span (/= ',') "left,right"; (c, d) = break (== 'g') b in a ++ "&" ++ c ++ "&" ++ d
  , takeWhile (/= 'c') "abcd" ++ dropWhile (/= 'c') "abcd" ++ snd (splitAt 1 "\128512z")
  , List.sort "sorted" ++ (if any (== 'q') "quick" && all (/= 'z') "quick" then "yes" else "no")
  ]


-- R3, R6: patterns that can fail inside a record

data Point = Point { _x :: Int, _y :: Int }

data Line = Line { _from :: Point, _to :: Maybe Point, _name :: String }

data Mark = Mark { _line :: Line, _rank :: !Int } | NoMark

kind :: Line -> Int
kind line =
  case line of
    Line { _from = Point 0 0 } -> 1
    Line (Point 0 y) Nothing _ -> 10 + y
    Line { _to = Just (Point x 5), _name = "five" } -> 100 + x
    Line _ (Just to) name | _x to > 50, length name > 1 -> _y to
    Line { _from = from, _to = Just Point { _x = 7 } } -> 1000 + _x from
    Line _ _ ('n' : _) -> 8
    _ -> 9

mark :: Mark -> Maybe Int -> Int
mark (Mark (Line _ Nothing _) 3) (Just n) = n
mark (Mark { _line = Line { _from = Point 1 y }, _rank = r }) _ | r > y = r - y
mark NoMark (Just 0) = 1
mark (Mark _ r) Nothing = r
mark _ _ = 2

-- the later alternative must not be reached when the test on the field succeeds, and must be when it fails
spiral :: Int -> Int
spiral n = if n < 0 then n else spiral (n + 1 - 1)

lazyField :: Line -> Int -> Int
lazyField line n =
  let heavy = spiral (n + 1) in
  case line of
    Line { _to = Nothing } -> n
    Line { _from = Point 1 _ } -> n + 1
    _ -> heavy


-- eta reduced synonyms

type Paired = (,) Int

type Table k = Either (Maybe k)

type Predicate = Int -> Bool

type Combine a = a -> a -> a

pair :: Bool -> Paired Bool
pair b = (if b then 1 else 2, b)

table :: Int -> Table Int String
table n = if n > 0 then Right "ok" else Left (Just n)

big :: Predicate
big = (> 3)

plus :: Combine Int
plus a b = a + b


-- tuples of four and more

four :: Int -> (Int, Bool, String, Maybe Int)
four n = (n, n > 2, "four", Just n)

five :: (Int, Int, Int, Int, Int) -> (Int, (Int, Int), Int)
five (a, b, 3, d, e) = (a + b, (d, e), 3)
five (a, _, c, _, _) = (a, (c, c), 0)

tuples :: [Int]
tuples =
  let (a, b, s, m) = four 3
      swap (p, q, r, t) = (t, r, q, p)
      (w, x, y, z) = swap (1, 2, 3, 4)
  in [a, if b then 1 else 0, length s, maybe 0 id m, w, x, y, z]
     ++ (case five (1, 2, 3, 4, 5) of (p, (q, r), t) -> [p, q, r, t])
     ++ (case five (1, 2, 4, 4, 5) of (p, (q, r), t) -> [p, q, r, t])
     ++ map (\(p, _, _, q) -> p * q) [(2, (), (), 5), (3, (), (), 6)]
     ++ (if (1, 2, 3, 4) < (1 :: Int, 2 :: Int, 4 :: Int, 0 :: Int) && (1, 'a', 2, 3) == (1 :: Int, 'a', 2 :: Int, 3 :: Int) then [1] else [0])


-- unboxed numbers: the width of the type

byte :: Int -> Word8
byte (I# n) = W8# (wordToWord8# (int2Word# n))

ofByte :: Word8 -> Int
ofByte (W8# w) = I# (word2Int# (word8ToWord# w))

ofWord :: Word64 -> Int
ofWord (W64# w) = I# (word2Int# (word64ToWord# w))

addBytes :: Word8 -> Word8 -> Word8
addBytes (W8# a) (W8# b) = W8# (plusWord8# a b)

utf8Width :: Word8 -> Int
utf8Width (W8# w)
  | isTrue# (ltWord8# w 0x80#Word8) = 1
  | isTrue# (ltWord8# w 0xc0#Word8) = 0
  | isTrue# (ltWord8# w 0xe0#Word8) = 2
  | isTrue# (leWord8# w 0xef#Word8) = 3
  | True = 4

name8 :: Word8 -> Int
name8 (W8# w) =
  case w of
    0x22#Word8 -> 1
    0x5c#Word8 -> 2
    _ | isTrue# (eqWord8# w 0x0a#Word8) -> 3
    _ -> 4

count :: Int -> Int
count (I# n) = I# (go n 0#)
  where
    go :: Int# -> Int# -> Int#
    go 0# acc = acc
    go k acc = go (k -# 1#) (acc +# k *# 2#)

digits :: Int -> (# Int, Int #)
digits n = (# I# (quotInt# m 10#), I# (remInt# m 10#) #)
  where !(I# m) = n

between :: Int -> Int -> Int -> Bool
between (I# lo) (I# n) (I# hi) = isTrue# ((lo <=# n) `andI#` (n <=# hi))

letter :: Int -> Char
letter (I# n) = C# (chr# (n +# ord# 'a'#))

hash :: Word64 -> Word64 -> Word64
hash (W64# a) (W64# b) = W64# (wordToWord64# ((word64ToWord# a `xor#` word64ToWord# b) `timesWord#` 1099511628211##))

swap16 :: Word16 -> Int
swap16 (W16# w) = I# (word2Int# (narrow16Word# (byteSwap16# (word16ToWord# w))))

boxed :: Word8 -> Word8
boxed 0 = 255
boxed 10 = 11
boxed n = n * 2 + 1

unboxed :: [Int]
unboxed =
  [ ofByte (byte 511), ofByte (addBytes 250 10), ofByte (byte (-1)), ofByte (boxed 0), ofByte (boxed 10), ofByte (boxed 200) ]
  ++ map (utf8Width . byte) [65, 130, 0xc3, 0xe2, 0xf0]
  ++ map (name8 . byte) [0x22, 0x5c, 10, 11]
  ++ [ count 10, count 0 ]
  ++ (case digits 127 of (# a, b #) -> [a, b])
  ++ (case digits (-127) of (# a, b #) -> [a, b])
  ++ [ if between 1 n 5 then 1 else 0 | n <- [0, 1, 5, 6] ]
  ++ [ ofWord (hash 14695981039346656037 97), ofWord (hash 1 1), swap16 0x1234, swap16 0xff ]
  ++ [ I# (uncheckedIShiftL# 1# 63#), I# (uncheckedIShiftRA# -256# 4#), I# (word2Int# (uncheckedShiftRL# (int2Word# -1#) 60#)), I# (word2Int# (not# 0##)) ]
  ++ [ I# (9223372036854775807# +# 1#) ]


numbers :: [[Int]]
numbers =
  [ map vowels ["", "banana", "eel", "queue", "eeeie"]
  , map command ["", "run", "rug", "q", "-x", "-y", "-long", "-ab", "other"]
  , [ both s m | s <- ["", "a", "b", "bz", "bzz"], m <- [Nothing, Just 1, Just 2] ]
  , stringNumbers
  , [ outline b e | b <- [True, False], e <- [Left "abc", Right (Left 5), Right (Right (6, 7))] ]
  , [ outer e b | b <- [True, False], e <- [Left 1, Right Nothing, Right (Just 3), Right (Just 4)] ]
  , map kind
      [ Line (Point 0 0) Nothing "", Line (Point 0 4) Nothing "", Line (Point 1 4) (Just (Point 2 5)) "five", Line (Point 1 4) (Just (Point 51 6)) "ab"
      , Line (Point 1 4) (Just (Point 51 6)) "a", Line (Point 3 4) (Just (Point 7 5)) "x", Line (Point 3 4) Nothing "name", Line (Point 3 4) (Just (Point 2 5)) "fives" ]
  , [ mark m n
    | m <- [Mark (Line (Point 1 2) Nothing "") 3, Mark (Line (Point 1 2) (Just (Point 0 0)) "") 2, Mark (Line (Point 2 2) Nothing "") 4, NoMark]
    , n <- [Nothing, Just 0, Just 9] ]
  , [lazyField (Line (Point 1 1) Nothing "") 5, lazyField (Line (Point 1 1) (Just (Point 1 1)) "") 5]
  , [fst (pair True), fst (pair False), either (maybe 0 id) length (table 1), either (maybe 0 id) length (table (-3)), if big 4 then 1 else 0, plus 2 3]
  , tuples
  , unboxed
  ]


texts :: [String]
texts = stringTexts ++ [map letter [0, 3, 25], maybe "none" (\(a, b) -> a ++ "<>" ++ b) (breakOn "$$" "ab$$cd$$"), maybe "none" fst (breakOn "$$" "a$b")]
