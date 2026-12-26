module KernelBench where

-- One larger case per kernel and pilot, alone in a run of the program: pilots.py --bench gives the times at a size and at four
-- times the size, in Haskell and in Firmiana. No case may be quadratic where Haskell's is not.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.List as List
import qualified Data.Map.Strict as Map

import qualified AST.Prim.Name as N
import qualified Bytes.Decode as D
import qualified Bytes.Encode as E
import qualified Elm.String as ES
import qualified KernelParser as Parser
import qualified KernelShow as Show
import qualified Optimize.DecisionTree as DT
import qualified Parse.Primitives as P
import qualified PilotPure as Pure
import qualified PilotUnify as Unify
import qualified String as S
import qualified Type.Store as Store


bench :: Int -> Int -> IO String
bench which size =
  case which of
    1 -> return (names size)
    2 -> return (strings size)
    3 -> return (builder size)
    4 -> codec size
    5 -> parser size
    6 -> return (show (List.foldl' (\total seed -> mix total (length (Pure.tree (DT.compile (Pure.branches 4 12 seed))))) 7 [1 .. size]))
    7 -> return (show (Show.checksum (Show.hexBytes (Store.run (Unify.large size)))))
    8 -> return (show (List.foldl' (\total seed -> mix total (length (Store.run (Unify.session (2 + seed `mod` 4) (1 + seed `mod` 5) seed)))) 7 [1 .. size]))
    9 -> return (byteString size)
    _ -> longText size


mix :: Int -> Int -> Int
mix total n =
  (total * 31 + n) `mod` 1000000007


-- | a map of names, filled and read in the order of the names
names :: Int -> String
names size =
  let
    made = map (\n -> N.fromString (S.fromChars ("name" ++ show (n * 7919 `mod` 1000003)))) [1 .. size]
    table = List.foldl' (\m (name, n) -> Map.insertWith (+) name n m) Map.empty (zip made [1 ..])
  in
  show (List.foldl' (\total name -> mix total (maybe 0 id (Map.lookup name table))) 7 made) ++ " "
    ++ show (List.foldl' (\total (name, n) -> mix (mix total n) (length (N.toChars name))) 7 (Map.toList table))


-- | one long string, made, joined, compared, escaped
strings :: Int -> String
strings size =
  let
    text = S.fromChars (concat (replicate size "ab\233\8364 c\\\"\n"))
    joined = S.join text 0x2E text
  in
  show (S.size joined) ++ Show.bool (joined == text) ++ Show.order (compare text (S.fromChars (S.toChars text))) ++ Show.string joined


builder :: Int -> String
builder size =
  let
    left = List.foldl' (\b n -> b <> B.intDec n <> B.char7 ',') mempty [1 .. size]
    right = mconcat (map (\n -> B.word32LE (fromIntegral n) <> B.charUtf8 '\8364' <> B.string7 "xy") [1 .. size])
  in
  Show.builder (left <> right)


codec :: Int -> IO String
codec size =
  do  let table = Map.fromList (map (\n -> (S.fromChars ("key" ++ show n), [n, n * n])) [1 .. size])
      let encoded = Show.built (E.dict32 E.string8 (E.list32 E.int) table)
      decoded <- D.fromByteString (D.dict32 D.string8 (D.list32 D.int)) encoded
      return (show (BS.length encoded) ++ either id (\m -> Show.bool (m == table) ++ show (Map.size m)) decoded)


-- | a let with many definitions over many lines
parser :: Int -> IO String
parser size =
  do  let source = "let\n" ++ concatMap (\n -> "  value" ++ show n ++ " = \n    [ first, (second" ++ show n ++ ", \233t\233), [] ]\n") [1 .. size] ++ "in\nvalue1\n"
      result <- P.fromByteString (Parser.spaces >> Parser.expression) Parser.End (Show.raw source)
      return (either Parser.problem (\e -> "parsed " ++ show (Show.checksum (Show.hexBytes (Parser.exp_ e)))) result)


byteString :: Int -> String
byteString size =
  let
    whole = BS.concat (map (\n -> BS.pack [fromIntegral n, 10, 200]) [1 .. size])
    walk total rest = if BS.null rest then total else let (line, more) = BS.span (/= 10) rest in walk (mix total (BS.length line)) (BS.drop 1 more)
  in
  show (BS.length whole) ++ " " ++ show (walk 7 whole) ++ " " ++ Show.bytes whole


-- | a string literal of many pieces, as the parser of strings gives them
longText :: Int -> IO String
longText size =
  do  result <- P.fromByteString (pieces size) Parser.End (Show.raw (concat (replicate size "some text and \233\8364 ")))
      return (either Parser.problem (\text -> Show.builder (ES.toBuilder text)) result)


pieces :: Int -> P.Parser Parser.Problem ES.String
pieces size =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    P.cok (ES.fromChunks (concatMap (\n -> [ES.Slice (P.plus pos (20 * n)) 20, ES.Escape 0x6E, ES.CodePoint 8364]) [0 .. size - 1])) (P.State end end indent cur modes)
