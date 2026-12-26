{-# LANGUAGE QuasiQuotes #-}
module KernelBytes where

-- ByteString, Builder, Literals, Bytes.Encode, Bytes.Decode.

import Data.Int (Int8, Int16, Int32, Int64)
import Data.Word (Word8, Word16, Word32, Word64)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.UTF8 as Utf8String
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified Bytes.Decode as D
import qualified Bytes.Encode as E
import qualified KernelShow as Show
import qualified Literals
import qualified String as S


byteStringLines :: [String]
byteStringLines =
  [ "raws " ++ Show.list Show.bytes Show.raws
  , "toString " ++ Show.list (Show.chars . Utf8String.toString) Show.raws
  , "unpack " ++ Show.list (Show.chars . BS8.unpack) Show.raws
  , "pack " ++ Show.list (Show.bytes . BS8.pack) Show.texts
  , "length " ++ Show.list (show . BS.length) Show.raws
  , "null " ++ concatMap (Show.bool . BS.null) (slices Show.raws)
  , "==" ++ concatMap (\x -> concatMap (\y -> Show.bool (x == y)) (slices Show.raws)) Show.raws
  , "/= " ++ concatMap (\x -> concatMap (\y -> Show.bool (x /= y)) (slices Show.raws)) (slices Show.raws)
  , "append " ++ Show.list (\x -> Show.bytes (BS.drop 1 x <> x)) Show.raws
  , "concat " ++ Show.bytes (BS.concat (slices Show.raws)) ++ Show.bytes (BS.concat [])
  , "replicate " ++ Show.list (\n -> Show.bytes (BS.replicate n 0xFE)) [0, 1, 5, 41, 70000]
  , "take " ++ Show.list (\x -> Show.list (\n -> Show.bytes (BS.take n x)) sizes) raws
  , "drop " ++ Show.list (\x -> Show.list (\n -> Show.bytes (BS.drop n x)) sizes) raws
  , "drop take " ++ Show.list (\x -> Show.list (\n -> Show.bytes (BS.take 2 (BS.drop n x))) sizes) raws
  , "splitAt " ++ Show.list (\x -> Show.list (\n -> pair (BS.splitAt n x)) sizes) raws
  , "span " ++ Show.list (pair . BS.span (\w -> w >= 0x61)) raws
  , "index " ++ Show.list (\x -> Show.list (\i -> show (BS.index x i)) [0 .. BS.length x - 1]) (filter (\x -> BS.length x < 100) raws)
  , "indexChar " ++ Show.list (\x -> show (Char.ord (BS8.index x 0))) (filter (not . BS.null) raws)
  , "foldr " ++ Show.list (\x -> show (length (BS.foldr (:) [] x))) raws
  , "breakSubstring " ++ Show.list (\n -> Show.list (\x -> pair (BS.breakSubstring n x)) raws) needles
  , "isInfixOf " ++ concatMap (\n -> concatMap (\x -> Show.bool (BS.isInfixOf n x)) raws) needles
  , "isPrefixOf " ++ concatMap (\n -> concatMap (\x -> Show.bool (BS.isPrefixOf n x)) raws) needles
  , "isSuffixOf " ++ concatMap (\n -> concatMap (\x -> Show.bool (BS.isSuffixOf n x)) raws) needles
  , "lines " ++ Show.list (Show.list Show.bytes . BS8.lines) raws
  , "unlines " ++ Show.bytes (BS8.unlines (take 40 raws)) ++ Show.bytes (BS8.unlines [])
  , "break " ++ Show.list (pair . BS8.break (== '.')) raws
  , "count " ++ Show.list (show . BS8.count 'a') raws
  , "dropWhile " ++ Show.list (Show.bytes . BS8.dropWhile (\c -> c == ' ' || c == 'a')) raws
  , "takeWhile " ++ Show.list (Show.bytes . BS8.takeWhile (\c -> c /= 'c')) raws
  , "filter " ++ Show.list (Show.bytes . BS8.filter (\c -> c /= '.')) raws
  , "map " ++ Show.list (Show.bytes . BS8.map (\c -> if c == '.' then '/' else c)) raws
  , "uncons " ++ Show.list (\x -> maybe "-" (\(c, rest) -> show (Char.ord c) ++ Show.bytes rest) (BS8.uncons x)) raws
  ]


-- | the same bytes as parts of other buffers
slices :: [BS.ByteString] -> [BS.ByteString]
slices xs =
  map (\x -> BS.take (BS.length x) (BS.drop 3 (BS.pack [1, 2, 3] <> x <> BS.pack [4]))) xs


raws :: [BS.ByteString]
raws =
  Show.raws ++ slices (take 70 Show.raws)


sizes :: [Int]
sizes =
  [-1, 0, 1, 2, 3, 7, 100, 39000, 1000000]


needles :: [BS.ByteString]
needles =
  [ BS.empty, Show.raw "a", Show.raw ".", Show.raw "abc", Show.raw "Kernel.", Show.raw "\8364", Show.raw "\8364!", BS.pack [0x80], BS.pack [0xFF], BS.take 1 (BS.drop 1 (Show.raw "xay")) ]


pair :: (BS.ByteString, BS.ByteString) -> String
pair (a, b) =
  Show.bytes a ++ "|" ++ Show.bytes b


builderLines :: [String]
builderLines =
  [ "char7 " ++ Show.list (Show.builder . B.char7) ['\0', 'a', '\127']
  , "charUtf8 " ++ Show.list (Show.builder . B.charUtf8) ['\0', 'a', '\127', '\128', '\2047', '\2048', '\65535', '\65536', '\1114111']
  , "string7 " ++ Show.list (Show.builder . B.string7) (filter (all (< '\128')) Show.texts)
  , "stringUtf8 " ++ Show.list (Show.builder . B.stringUtf8) Show.texts
  , "intDec " ++ Show.list (Show.builder . B.intDec) ints
  , "word64Dec " ++ Show.list (Show.builder . B.word64Dec) words64
  , "int8 " ++ Show.list (Show.builder . B.int8) [0, 1, -1, 127, -128]
  , "int16LE " ++ Show.list (Show.builder . B.int16LE) [0, 1, -1, 258, 32767, -32768]
  , "int32LE " ++ Show.list (Show.builder . B.int32LE) [0, 1, -1, 16909060, 2147483647, -2147483648]
  , "int64LE " ++ Show.list (Show.builder . B.int64LE) [0, 1, -1, 72623859790382856, 9223372036854775807, -9223372036854775808]
  , "word8 " ++ Show.list (Show.builder . B.word8) [0, 1, 127, 128, 255]
  , "word16LE " ++ Show.list (Show.builder . B.word16LE) [0, 1, 258, 65535]
  , "word32LE " ++ Show.list (Show.builder . B.word32LE) [0, 1, 16909060, 4294967295]
  , "word64LE " ++ Show.list (Show.builder . B.word64LE) words64
  , "byteString " ++ Show.list (Show.builder . B.byteString) raws
  , "mconcat " ++ Show.builder (mconcat (map B.byteString raws)) ++ Show.builder (mconcat []) ++ Show.builder mempty
  , "left " ++ Show.builder (List.foldl' (\b n -> b <> B.intDec n) mempty [1 .. 200000])
  , "right " ++ Show.builder (foldr (\n b -> B.intDec n <> b) mempty [1 .. 200000])
  , "shared " ++ Show.builder (let x = B.stringUtf8 "ab\8364" in x <> x <> x)
  , "lazy " ++ show (LBS.length (B.toLazyByteString (B.stringUtf8 Show.long)))
  ]


ints :: [Int]
ints =
  Show.numbers ++ map negate Show.numbers ++ [2147483647, 2147483648, -2147483648, 4294967296, 9223372036854775807, -9223372036854775808]


words64 :: [Word64]
words64 =
  [0, 1, 255, 4294967295, 4294967296, 72623859790382856, 9223372036854775807, 9223372036854775808, 18446744073709551615]


literalLines :: [String]
literalLines =
  [ "b " ++ Show.builder [Literals.b|plain \ntext\t\\ \x00\xFF\x9a|] ++ Show.builder [Literals.b||] ++ Show.builder [Literals.b|é€😀|]
  , "builder " ++ Show.builder [Literals.builder|function (a) { return "\\n" }|]
  , "table " ++ concatMap (\n -> Show.hex (Literals.at hexTable (fromIntegral n))) [0 .. 255 :: Int]
  , "fsm " ++ concatMap (\n -> Show.hex (Literals.next machine (fromIntegral n) 0)) [0 .. 255 :: Int]
  , "fsm " ++ Show.list (\x -> show (BS.foldr (\w next -> \state -> next (Literals.next machine w state)) id x 0)) raws
  ]


hexTable :: Literals.Table
hexTable =
  [Literals.table|
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    0 1 2 3 4 5 6 7 8 9 _ _ _ _ _ _
    _ a b c d e f _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ A B C D E F _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
  |]


-- | pairs of an even and an odd class
machine :: Literals.FSM
machine =
  [Literals.fsm|
    0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1
    0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1
    0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1
    0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1
    0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1
    0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1
    0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1
    0 1 0 1 0 1 0 1 0 1 0 1 0 1 0 1
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    -------------------------------
    1 2 3
    2 0 1
    0 3 0
    3 3 1
  |]


-- CODERS


encodeLines :: [String]
encodeLines =
  [ "u8 " ++ Show.list (Show.builder . E.u8) [0, 1, 255]
  , "u16 " ++ Show.list (Show.builder . E.u16) [0, 258, 65535]
  , "u32 " ++ Show.list (Show.builder . E.u32) [0, 16909060, 4294967295]
  , "u64 " ++ Show.list (Show.builder . E.u64) words64
  , "i8 " ++ Show.list (Show.builder . E.i8) [0, 1, -1, 127, -128]
  , "i16 " ++ Show.list (Show.builder . E.i16) [0, 258, -2, 32767, -32768]
  , "i32 " ++ Show.list (Show.builder . E.i32) [0, 16909060, -2, 2147483647, -2147483648]
  , "i64 " ++ Show.list (Show.builder . E.i64) [0, -2, 9223372036854775807]
  , "int " ++ Show.list (Show.builder . E.int) ints
  , "bool " ++ Show.list (Show.builder . E.bool) [True, False]
  , "char " ++ Show.list (Show.builder . E.char) ['\0', 'a', '\127', '\128', '\2047', '\2048', '\65535', '\65536', '\1114111']
  , "chars64 " ++ Show.list (Show.builder . E.chars64) Show.texts
  , "maybe " ++ Show.builder (E.maybe E.u16 (Just 7)) ++ Show.builder (E.maybe E.u16 Nothing)
  , "list " ++ Show.builder (E.list8 E.u8 [1, 2, 3]) ++ Show.builder (E.list16 E.u8 [1, 2, 3]) ++ Show.builder (E.list32 E.u8 []) ++ Show.builder (E.list32 E.int [1 .. 10000])
  , "dict " ++ Show.builder (E.dict8 E.string8 E.int dictionary) ++ Show.builder (E.dict16 E.string8 E.int dictionary) ++ Show.builder (E.dict32 E.string8 E.int dictionary)
  , "set " ++ Show.builder (E.set8 E.int numbers) ++ Show.builder (E.set16 E.int numbers) ++ Show.builder (E.set32 E.int numbers)
  , "string " ++ Show.list (\s -> Show.builder (E.string8 s) ++ Show.builder (E.string16 s) ++ Show.builder (E.string32 s)) (filter (\s -> S.size s < 256) strings)
  , "byteString64 " ++ Show.list (Show.builder . E.byteString64) raws
  ]


strings :: [S.String]
strings =
  map S.fromChars Show.texts


dictionary :: Map.Map S.String Int
dictionary =
  Map.fromList (zip (filter (\s -> S.size s < 256) strings) [1 ..])


numbers :: Set.Set Int
numbers =
  Set.fromList Show.numbers


decodeLines :: IO [String]
decodeLines =
  sequence
    [ decode "u8" show D.u8 (E.u8 200)
    , decode "u16" show D.u16 (E.u16 51966)
    , decode "u32" show D.u32 (E.u32 3735928559)
    , decode "u64" show D.u64 (E.u64 18446744073709551614)
    , decode "i8" show D.i8 (E.i8 (-3))
    , decode "i16" show D.i16 (E.i16 (-300))
    , decode "i32" show D.i32 (E.i32 (-70000))
    , decode "i64" show D.i64 (E.i64 (-9223372036854775808))
    , decode "int" show D.int (E.int (-5000000000))
    , decode "bool" Show.bool D.bool (E.bool True)
    , decode "bool" Show.bool D.bool (E.bool False)
    , decode "bool" Show.bool D.bool (E.u8 2)
    , decode "char" (show . Char.ord) D.char (E.char 'a')
    , decode "char" (show . Char.ord) D.char (E.char '\233')
    , decode "char" (show . Char.ord) D.char (E.char '\8364')
    , decode "char" (show . Char.ord) D.char (E.char '\1114111')
    , decode "codePoint" show D.codePoint (E.codePoint 0xD800)
    , decode "codePoint" show D.codePoint (E.codePoint 0xDFFF)
    , decode "codePoint" show D.codePoint (E.codePoint 0x10FFFF)
    , decode "codePoint" show D.codePoint (E.codePoint 0x7F)
    , decode "chars64" Show.chars D.chars64 (E.chars64 "a\233\8364\128512.")
    , decode "maybe" (maybe "-" show) (D.maybe D.u16) (E.maybe E.u16 (Just 7))
    , decode "maybe" (maybe "-" show) (D.maybe D.u16) (E.maybe E.u16 Nothing)
    , decode "maybe" (maybe "-" show) (D.maybe D.u16) (E.u8 3)
    , decode "list8" (Show.list show) (D.list8 D.u8) (E.list8 E.u8 [1, 2, 3])
    , decode "list16" (Show.list show) (D.list16 D.u8) (E.list16 E.u8 [1, 2, 3])
    , decode "list32" (Show.list show) (D.list32 D.u8) (E.list32 E.u8 [1, 2, 3])
    , decode "list32" (Show.list show) (D.list32 D.u8) (E.u32 1000000)
    , decode "list of lists" (Show.list (Show.list show)) (D.list8 (D.list8 D.u8)) (E.list8 (E.list8 E.u8) [[1, 2], [], [3]])
    , decode "dict8" dict (D.dict8 D.string8 D.int) (E.dict8 E.string8 E.int small)
    , decode "dict16" dict (D.dict16 D.string8 D.int) (E.dict16 E.string8 E.int small)
    , decode "dict32" dict (D.dict32 D.string8 D.int) (E.dict32 E.string8 E.int small)
    , decode "set8" (Show.list show . Set.toList) (D.set8 D.int) (E.set8 E.int (Set.fromList [3, 1, 2]))
    , decode "set16" (Show.list show . Set.toList) (D.set16 D.int) (E.set16 E.int (Set.fromList [3, 1, 2]))
    , decode "set32" (Show.list show . Set.toList) (D.set32 D.int) (E.set32 E.int (Set.fromList [3, 1, 2]))
    , decode "string8" Show.string D.string8 (E.string8 (S.fromChars "a\8364b"))
    , decode "string16" Show.string D.string16 (E.string16 (S.fromChars "a\8364b"))
    , decode "string32" Show.string D.string32 (E.string32 (S.fromChars "a\8364b"))
    , decode "byteString64" Show.bytes D.byteString64 (E.byteString64 (BS.pack [0xFF, 0, 0x80]))
    , decode "fmap" show (fmap (+ 1) D.int) (E.int 4)
    , decode "pure" show (pure 4 :: D.Decoder Int) mempty
    , decode "ap" show ((,) <$> D.int <*> D.u8) (E.int 4 <> E.u8 9)
    , decode "bind" (Show.list show) (D.u8 >>= \n -> if n == 2 then (\a b -> [a, b]) <$> D.u8 <*> D.u8 else fmap (: []) D.u8) (E.u8 2 <> E.u8 8 <> E.u8 9)
    , decode "map1" show (D.map1 (+ 1) D.u8) (E.u8 1)
    , decode "map2" (Show.list show) (D.map2 (\a b -> [a, b]) D.u8 D.u8) (bytes 2)
    , decode "map3" (Show.list show) (D.map3 (\a b c -> [a, b, c]) D.u8 D.u8 D.u8) (bytes 3)
    , decode "map4" (Show.list show) (D.map4 (\a b c d -> [a, b, c, d]) D.u8 D.u8 D.u8 D.u8) (bytes 4)
    , decode "map5" (Show.list show) (D.map5 (\a b c d e -> [a, b, c, d, e]) D.u8 D.u8 D.u8 D.u8 D.u8) (bytes 5)
    , decode "map6" (Show.list show) (D.map6 (\a b c d e f -> [a, b, c, d, e, f]) D.u8 D.u8 D.u8 D.u8 D.u8 D.u8) (bytes 6)
    , decode "map7" (Show.list show) (D.map7 (\a b c d e f g -> [a, b, c, d, e, f, g]) D.u8 D.u8 D.u8 D.u8 D.u8 D.u8 D.u8) (bytes 7)
    , whole "long list" (show . List.foldl' (\sum n -> (sum * 31 + n) `mod` 1000000007) 7) (D.list32 D.int) (E.list32 E.int [1 .. 100000])
    , whole "long dict" (show . Map.size) (D.dict32 D.int D.int) (E.dict32 E.int E.int (Map.fromList (zip [1 .. 20000] [1 ..])))
    , whole "long chars" Show.chars D.chars64 (E.chars64 Show.long)
    , whole "long string" Show.string D.string32 (E.string32 (S.fromChars Show.long))
    , whole "long bytes" Show.bytes D.byteString64 (E.byteString64 (Show.raw Show.long))
    ]
  where
    small = Map.fromList (map (\s -> (S.fromChars s, length s)) ["zz", "a", "\8364", "bb"])
    dict m = Show.list (\(k, v) -> Show.string k ++ show v) (Map.toList m)
    bytes n = mconcat (map E.u8 (take n [1 ..]))


-- | the value; then the same bytes cut short at each place, and with a byte too many
decode :: String -> (a -> String) -> D.Decoder a -> B.Builder -> IO String
decode name text decoder input =
  do  let buffer = Show.built input
      let size = BS.length buffer
      results <- mapM (D.fromByteString decoder) (buffer : (buffer <> BS.pack [0]) : map (\n -> BS.take n buffer) [0 .. size - 1])
      return (name ++ " " ++ Show.list (either (\message -> "!" ++ message) text) results)


whole :: String -> (a -> String) -> D.Decoder a -> B.Builder -> IO String
whole name text decoder input =
  do  result <- D.fromByteString decoder (Show.built input)
      return (name ++ " " ++ either (\message -> "!" ++ message) text result)


-- | random bytes for decoders whose bytes can be wrong
garbageLines :: IO [String]
garbageLines =
  do  chars <- mapM (D.fromByteString D.chars64) (map prefixed garbage)
      lists <- mapM (D.fromByteString (D.list8 (D.maybe D.bool))) garbage
      return
        [ "chars64 " ++ Show.list (either (\message -> "!" ++ message) Show.chars) chars
        , "list8 " ++ Show.list (either (\message -> "!" ++ message) (Show.list (maybe "-" Show.bool))) lists
        ]
  where
    prefixed bs = Show.built (E.u64 (fromIntegral (BS.length bs)) <> B.byteString bs)


garbage :: [BS.ByteString]
garbage =
  map (\seed -> BS.pack (map (\n -> fromIntegral (n `mod` (if seed `mod` 2 == 0 then 4 else 256))) (Show.randoms (seed `mod` 9 + 1) seed))) [1 .. 300]
