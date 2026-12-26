module KernelShow where

-- The inputs of the kernel cases and the form they are printed in (ASCII only).

import Data.Word (Word8)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.UTF8 as Utf8String
import qualified Data.Char as Char
import qualified Data.List as List

import qualified String as S


-- | few bytes as they are, many as their number and a checksum
bytes :: BS.ByteString -> String
bytes bs =
  if BS.length bs <= 40 then hexes (BS.foldr (:) [] bs) else show (BS.length bs) ++ "#" ++ show (checksum (BS.foldr (:) [] bs))


hexes :: [Word8] -> String
hexes ws =
  "<" ++ concatMap hex ws ++ ">"


hex :: Word8 -> String
hex w =
  [ digit (fromIntegral w `div` 16), digit (fromIntegral w `mod` 16) ]


digit :: Int -> Char
digit n =
  if n < 10 then Char.chr (48 + n) else Char.chr (87 + n)


checksum :: [Word8] -> Int
checksum ws =
  List.foldl' (\sum w -> (sum * 31 + fromIntegral w) `mod` 1000000007) 7 ws


-- | a text as its UTF-8, for a checksum
hexBytes :: String -> [Word8]
hexBytes s =
  BS.foldr (:) [] (raw s)


builder :: B.Builder -> String
builder b =
  bytes (LBS.toStrict (B.toLazyByteString b))


built :: B.Builder -> BS.ByteString
built b =
  LBS.toStrict (B.toLazyByteString b)


raw :: String -> BS.ByteString
raw s =
  Utf8String.fromString s


string :: S.String -> String
string s =
  builder (S.toBuilder s)


chars :: String -> String
chars s =
  if length s <= 24 then "[" ++ List.intercalate " " (map (show . Char.ord) s) ++ "]"
  else show (length s) ++ "@" ++ show (List.foldl' (\sum c -> (sum * 31 + Char.ord c) `mod` 1000000007) 7 s)


bool :: Bool -> String
bool b =
  if b then "T" else "F"


order :: Ordering -> String
order o =
  case o of
    LT -> "<"
    EQ -> "="
    GT -> ">"


list :: (a -> String) -> [a] -> String
list f xs =
  "{" ++ List.intercalate "," (map f xs) ++ "}"


long :: String
long =
  concat (replicate 3000 "abc.DEF_9\233\8364")


texts :: [String]
texts =
  [ "", "a", "b", "z", "A", "Z", "0", "9", "_", ".", "aa", "ab", "b", "ba", "a.b", "..", ".a", "a.", "a1", "a9", "abc", "abd", "ABC"
  , "Abc.Def", "Elm.Kernel.List", "Elm.Kernel.", "Elm.Kernel", "comparable", "comparable1", "comparabl", "appendableX", "compappend", "compappend2"
  , "number", "number0", "numbe", "numbers_are_good", "main", "type", "x\ny\tz", "\"q\\\"", "a'b"
  , "\233", "\255", "\256", "e\769", "\2047", "\2048", "\8364", "\65533", "\65535", "\65536", "\128512", "\1114111"
  , "a\233b\8364c\128512d", "\128512\128512", "\8364.\8364.", "abcdefg", "abcdefgh", "abcdefghi", "abcdefghijklmnop", "abcdefghijklmnoq"
  , "The quick brown fox jumps over the lazy dog", long, long ++ "!", 'x' : long
  ]


-- | valid and not, as they can be in a file
raws :: [BS.ByteString]
raws =
  map Utf8String.fromString texts ++ map BS.pack
    [ [0], [0x80], [0xBF], [0xC0], [0xC1, 0x80], [0xC3], [0xC3, 0x28], [0xC3, 0xC3], [0xE2, 0x82], [0xE2, 0x28, 0xAC], [0xE0, 0x80, 0x80]
    , [0xED, 0xA0, 0x80], [0xED, 0x9F, 0xBF], [0xF0, 0x9F, 0x98], [0xF0, 0x80, 0x80, 0x80], [0xF4, 0x8F, 0xBF, 0xBF], [0xF4, 0x90, 0x80, 0x80]
    , [0xF5, 0x80, 0x80, 0x80], [0xF8, 0x88, 0x80, 0x80, 0x80], [0xFE], [0xFF], [0xFF, 0xFF], [0x61, 0xFF, 0x62], [0x41, 0xC3], [0x61, 0xE2, 0x82, 0xAC, 0x80]
    , [0x61, 0x0A, 0x62, 0x0A], [0x0A], [0x0A, 0x0A, 0x61], [0x0D, 0x0A], [0x20, 0x20, 0x61], [0xC2, 0xAA], [0xC2, 0xB5], [0xCE, 0xA9], [0xCF, 0x89]
    ]


numbers :: [Int]
numbers =
  [0, 1, 2, 9, 10, 25, 26, 27, 51, 52, 99, 100, 101, 127, 128, 255, 256, 259, 260, 261, 999, 1000, 2599, 2600, 9999, 10000, 25999, 26000, 99999, 100000, 999999, 1000000, 123456789]


-- | a generator of numbers that is the same on both sides
random :: Int -> Int
random seed =
  (seed * 1103515245 + 12345) `mod` 2147483648


randoms :: Int -> Int -> [Int]
randoms count seed =
  if count <= 0 then [] else let next = random seed in (next `div` 65536) : randoms (count - 1) next
