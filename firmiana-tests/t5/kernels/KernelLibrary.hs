{-# LANGUAGE TemplateHaskell #-}
module KernelLibrary where

-- The libraries of T5-rules3: graphs, arrays, the queue, Text.Read, the bits of an Integer, categories of characters, edit
-- distance, SHA-256, embedded files, the environment as a value.

import qualified Control.Monad.State.Strict as State
import Data.Array (Array, (!))
import qualified Data.Array as Array
import Data.Bits ((.&.), (.|.), complement, shiftL, shiftR, xor)
import qualified Data.ByteString.Lazy as BL
import qualified Data.ByteString.UTF8 as Utf8
import qualified Data.Char as Char
import qualified Data.Digest.Pure.SHA as SHA
import Data.Functor.Identity (Identity(..))
import qualified Data.Graph as G
import qualified Data.List as List
import Data.Maybe (fromMaybe)
import qualified Data.Sequence as Seq
import Data.Word (Word32, Word64)
import qualified Numeric
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)
import Text.Read (readMaybe)

import qualified Firmiana.Mono.CRuntime as CRuntime
import Firmiana.Mono.Embed (embedFiles, embedFilesMt)
import qualified Firmiana.Mono.Overlay as Overlay
import qualified Firmiana.Mono.Sized as Sized
import qualified Graph
import qualified Reporting.Suggest as Suggest


libraryLines :: [String]
libraryLines = concat
  [ map ("scc " ++) graphLines, map ("toSCC " ++) componentLines, map ("array " ++) arrayLines, map ("queue " ++) queueLines, map ("read " ++) readLines
  , map ("bits " ++) bitLines, map ("char " ++) charLines, map ("distance " ++) distanceLines, map ("sha " ++) shaLines, map ("embedded " ++) embeddedLines
  , map ("environment " ++) environmentLines, map ("single " ++) singleLines, map ("recursive " ++) recursiveLines, map ("delayed " ++) delayedLines ]


-- a small generator, so that both programs have the same cases
random :: Int -> Int -> [Int]
random count seed =
  if count == 0 then [] else let next = (seed * 1103515245 + 12345) `mod` 2147483648 in (next `div` 65536) : random (count - 1) next


-- | (vertex, its edges), some of them to no vertex; the keys are not in order
edgesOf :: Int -> Int -> Int -> [(Int, [Int])]
edgesOf seed size degree =
  let keys = List.nub [ r `mod` (3 * size) | r <- random size seed ]
  in [ (k, [ r `mod` (3 * size) | r <- random ((k * seed) `mod` (degree + 1)) (seed + k) ]) | k <- keys ]


dense :: Int -> Int -> Int -> [(Int, [Int])]
dense seed size degree =
  [ (k, [ r `mod` size | r <- random degree (seed * 31 + k) ]) | k <- [size - 1, size - 2 .. 0] ]


graphLines :: [String]
graphLines =
  [ List.intercalate " " (map shown (G.stronglyConnComp [ ('n' : show k, k, es) | (k, es) <- g ])) | g <- graphs ]
  ++ [ show (length (G.stronglyConnComp [ (k, k, [k + 1]) | k <- [1 .. 20000 :: Int] ])), show (map (length . G.flattenSCC) (G.stronglyConnComp [ (k, k, [k `mod` 20000 + 1]) | k <- [1 .. 20000 :: Int] ])) ]
  where
    shown c = case c of
      G.AcyclicSCC n -> n
      G.CyclicSCC ns -> "[" ++ List.intercalate "," ns ++ "]"


graphs :: [[(Int, [Int])]]
graphs =
  [] : [(5, [])] : [(5, [5])] : [(2, [1]), (1, [2])] : [ edgesOf s n d | s <- [1 .. 12], (n, d) <- [(4, 2), (9, 3), (30, 3)] ] ++ [ dense s n d | s <- [1 .. 12], (n, d) <- [(5, 1), (8, 2), (40, 1), (40, 2)] ]


-- the compiler's own module on top of it
componentLines :: [String]
componentLines =
  [ List.intercalate " " (map shown (Graph.toSCC [ Graph.Node k ('v' : show k) es | (k, es) <- g ])) | g <- graphs ]
  where
    shown c = case c of
      Graph.Acyclic (Graph.Node k v _) -> show k ++ v
      Graph.Cyclic component ->
        Graph.withComponent component (\n ns -> show (map Graph._key (n : ns)))
        ++ Graph.withMinimalCycle (Graph.RootSelector (\n _ -> (Graph._key n, Graph._value n))) component Graph._key
             (\root (Graph.MinimalCycle k ks) -> root ++ show (k : ks))


arrayLines :: [String]
arrayLines =
  [ show (Array.bounds squares), show [ squares ! i | i <- [3, 5 .. 9] ], show (Array.bounds none), show (texts ! 1) ]
  where
    squares = Array.array (3, 9) [ (i, i * i) | i <- [3 .. 9] ] :: Array Int Int
    none = Array.array (0, -1) [] :: Array Int Int
    texts = Array.listArray (0, 2) ["a", "b", "c"] :: Array Int String


queueLines :: [String]
queueLines =
  [ show (drain (Seq.empty Seq.|> 1 Seq.|> 2 Seq.|> 3)), show (drain Seq.empty) ]
  where
    drain :: Seq.Seq Int -> [Int]
    drain q = case Seq.viewl q of
      Seq.EmptyL -> []
      x Seq.:< rest -> x : drain (if x < 20 && even x then rest Seq.|> (x * 3) Seq.|> (x + 7) else rest)


readLines :: [String]
readLines =
  [ show t ++ " " ++ show (reads t :: [(Int, String)]) ++ " " ++ show (readMaybe t :: Maybe Int) ++ " " ++ show (fmap doubled (readMaybe t)) ++ " " ++ show (length (reads t :: [(Double, String)]))
    ++ " " ++ show (readMaybe t :: Maybe Word64)
  | t <- [ "", "0", "12", " 12 ", "12abc", "12 abc", "12.5", "12.", "12.x", "12e2", "12e", "12e-2x", "-5", "- 5", "--5", "-(5)", "(5)", "((5))", "(5", "( -5 )", "(-5)x", "+5", "0x1F", "0xg", "0X1f", "0o17", "0b101", "0b2"
         , "1_000", "007", "9223372036854775807", "9223372036854775808", "18446744073709551615", "x", "-", "\t7\n", "1.5e3", "0.1", "1e400", "5-3", "-.5", ".5", "0.5.5", "'5'", "\"5\"" ] ]
  ++ [ show (read "42" + 1 :: Int), show (read "2.5" * 2 :: Double) ]
  where
    doubled d = d * 2 :: Double


bitLines :: [String]
bitLines =
  [ show a ++ " " ++ show b ++ ": " ++ List.intercalate " " (map show [ a .&. b, a .|. b, a `xor` b, complement a, shiftL a 7, shiftL a 70, shiftR a 3, shiftR a 40 ])
  | a <- numbers, b <- numbers ]
  ++ [ Numeric.showHex (abs a) "h" | a <- numbers ]
  where
    numbers :: [Integer]
    numbers = [ 0, 1, -1, 2, -2, 255, 4294967295, 4294967296, -4294967296, 9223372036854775807, -9223372036854775808, 9223372036854775808, 18446744073709551615, -18446744073709551616, 340282366920938463463374607431768211455, -98765432109876543210987 ]


charLines :: [String]
charLines =
  [ show n ++ kind (toEnum n) | n <- [0 .. 12400] ++ [64200 .. 65600] ++ [69800 .. 69850] ++ [78890 .. 78915] ++ [113820 .. 113830] ++ [119150 .. 119165] ++ [917500 .. 917640], kind (toEnum n) /= "" ]
  where
    kind c = (if Char.isControl c then " control" else "") ++ (if Char.generalCategory c == Char.Space then " space" else "") ++ (if Char.generalCategory c == Char.Format then " format" else "")


distanceLines :: [String]
distanceLines =
  [ show a ++ " " ++ show b ++ " " ++ show (Suggest.distance a b) | a <- texts, b <- texts ]
  ++ [ show (map snd (Suggest.rank "lenght" id texts)) ]
  where
    texts = [ "", "a", "ab", "ba", "abc", "acb", "ca", "cabs", "length", "lenght", "legnth", "Maybe.map", "Maybe.map2", "naïve", "naive", replicate 70 'x', replicate 69 'x' ++ "yx" ]


shaLines :: [String]
shaLines =
  [ show n ++ " " ++ sha (take n (cycleOf n "abc λ")) | n <- [0, 1, 3, 47, 48, 49, 55, 56, 57, 63, 64, 65, 110, 119, 120, 1000] ]
  where
    cycleOf n t = concat (replicate (n `div` length t + 1) t)


sha :: String -> String
sha = SHA.showDigest . SHA.sha256 . BL.fromStrict . Utf8.fromString


embeddedLines :: [String]
embeddedLines =
  [ name ++ " " ++ show (length text) ++ " " ++ sha text | (name, text) <- runtimes ++ overlays ++ own ]
  where
    runtimes =
      [ ("prelude", CRuntime.prelude), ("preludeMt", CRuntime.preludeMt), ("closure", CRuntime.closureRuntime), ("closureMt", CRuntime.closureRuntimeMt), ("string", CRuntime.stringRuntime)
      , ("fdlibm", CRuntime.fdlibmRuntime), ("json", CRuntime.jsonRuntime), ("vdomDiffMt", CRuntime.vdomDiffRuntimeMt), ("vectorMt", CRuntime.vectorRuntimeMt), ("sched", CRuntime.schedRuntime) ]
    overlays = ("FmnOverlay", Overlay.overlaySource) : ("Vector", Overlay.vectorSource) : Overlay.sizedSources
    own = [ ("two files", $(embedFiles [ "runtime/fmn_case.h", "overlay/Iter.fmn" ]) ++ "end"), ("MT", $(embedFilesMt [ "runtime/fmn_sort.h" ])) ]


environmentLines :: [String]
environmentLines =
  [ show [ switchOn, switchOff, missing, both ], show text, show number, show (chosen, unchosen) ]


switchOn, switchOff, missing, both :: Bool
switchOn = unsafePerformIO (fmap (== Just "1") (lookupEnv "T5_SWITCH"))
switchOff = unsafePerformIO (fmap (/= Just "1") (lookupEnv "T5_SWITCH"))
missing = unsafePerformIO $ fmap (== Nothing) (lookupEnv "T5_MISSING")
both = unsafePerformIO (do { a <- lookupEnv "T5_SWITCH"; b <- lookupEnv "T5_EMPTY"; return (a /= Nothing && b == Just "") })


-- as Firmiana.Mono.MtSelect.forced
chosen, unchosen :: Maybe Bool
chosen =
  unsafePerformIO $
    do  v <- lookupEnv "T5_SWITCH"
        return (case v of { Just "1" -> Just True; Just "0" -> Just False; _ -> Nothing })
unchosen =
  unsafePerformIO $
    do  v <- lookupEnv "T5_MISSING"
        return (if v == Nothing then Nothing else Just True)


text :: Maybe String
text = unsafePerformIO (lookupEnv "T5_TEXT")


number :: Int
number = unsafePerformIO (fmap (fromMaybe 300 . (>>= readMaybe)) (lookupEnv "T5_NUMBER"))


data Color = Red | Green | Blue
  deriving (Eq, Show, Enum, Bounded)


data Shape
  = Dot
  | Circle { _name :: String, _size :: Int }
  | Square { _name :: String, _corner :: Bool }


singleLines :: [String]
singleLines =
  [ show (length Sized.allSized), concatMap letter [minBound .. maxBound], concatMap letter [minBound ..]
  , concatMap _name [Circle "c" 1, Square "s" True] ++ show (map _size [Circle "c" 7]), concatMap describe [Dot, Square "q" False]
  , show (iterate (* 3) 2 !! 5), show (iterate (+ 1) 4 !! 0)
  , show (List.genericIndex [10, 20, 30 :: Int] (2 :: Word32))
  , show (runIdentity (traverse (Identity . (+ 1)) [1, 2, 3 :: Int])), show (runIdentity (do { a <- Identity 4; b <- pure (a * 2); return (a + b :: Int) }))
  ]
  where
    letter c = case c of { Red -> "r"; Green -> "g"; Blue -> "b" }
    describe s = case s of { Dot -> "."; _ -> _name s }


-- a value that needs itself after its first step, as AST.Optimized.dDecider
recursiveLines :: [String]
recursiveLines =
  [ show (State.runState tree [2, 2, 0, 1, 2, 1, 0, 9]) ]
  where
    tree :: State.State [Int] String
    tree =
      do  tag <- State.state (\s -> case s of { [] -> (0, []); x : xs -> (x, xs) })
          case tag of
            2 -> (\a b -> "(" ++ a ++ b ++ ")") <$> tree <*> tree
            1 -> fmap ('-' :) tree
            _ -> return "."


-- R7: the value is needed only where the guards fall through; computed earlier it stops the program
delayedLines :: [String]
delayedLines =
  [ show (orFirst (Just 20) []), show (orFirst (Just 2) [5]), show (orFirst Nothing [7]) ]


orFirst :: Maybe Int -> [Int] -> Int
orFirst limit xs =
  let first = head xs * 2 + length (filter even xs)
      rest = sum (tail xs) + maximum xs
  in
  case limit of
    Just n | n > 10 -> n
    _ -> first + rest
