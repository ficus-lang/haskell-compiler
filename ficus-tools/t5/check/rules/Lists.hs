module Lists (numbers, texts) where

-- R12: the functions of lists, Maybe, Either and pairs that elm/core does not have or has otherwise; R20: endless lists.

import Control.Applicative ((<|>))
import Control.Arrow (first, second, (***), (&&&))
import Data.Either (lefts, rights, partitionEithers)
import Data.Function (on)
import qualified Data.List as List
import Data.List ((\\))
import qualified Data.Maybe as Maybe
import qualified Data.Text as Text
import qualified Data.Tuple as Tuple
import Data.Word (Word16)


xs, ys :: [Int]
xs = [5, 3, 8, 3, 1, 8]
ys = [3, 9, 1]

-- laziness: what is not needed must not run

spin :: Int -> Int
spin n = if n < 0 then n else spin (n + 1 - 1)

spinMaybe :: Int -> Maybe Int
spinMaybe n = if n < 0 then Nothing else spinMaybe (n + 1 - 1)

byFirst :: [(Int, Char)]
byFirst = [(2, 'a'), (1, 'b'), (2, 'c'), (1, 'd')]

owned :: Int -> [Bool] -> [Bool]
owned n given = take n (given ++ repeat True)

numbered :: [String] -> [(Int, String, Char)]
numbered names = [ (i, n, c) | (i, n, c) <- zip3 [1 ..] names "xyz" ]

-- a local function without a signature, at one type only
places :: [Int] -> String
places list =
  let number k = show k ++ ";"
      every f = concat [ f i | i <- list ]
      size t = length t + 1
  in every number ++ number (size list)

numbers :: [[Int]]
numbers =
  [ [head xs, last xs, xs !! 2, maximum xs, minimum xs, sum xs, product ys, length xs]
  , init xs, tail xs, List.nub xs, List.sort xs, List.delete 3 xs, xs \\ ys, List.intersect xs ys
  , List.nubBy (\a b -> even a == even b) xs
  , concat (List.transpose [xs, ys, [7]])
  , scanr (+) 0 ys
  , concat (List.tails ys)
  , Maybe.catMaybes [Just 1, Nothing, Just 3]
  , Maybe.maybeToList (Just 4) ++ Maybe.maybeToList Nothing
  , [1, 3 .. 10], [10, 8 .. 1], [5, 4 .. 5], [3 .. 1]
  , lefts [Left 1, Right 'a', Left 2]
  , [List.foldr1 (-) xs, List.foldl1 (-) xs, List.foldl1' (-) ys]
  , zipWith (+) [10 ..] ys, zipWith (\a i -> a * i) ys (map (* 2) [0 ..])
  , snd (List.mapAccumL (\s x -> (s + x, s * x)) 0 xs)
  , List.sortBy (compare `on` negate) xs
  , List.sortBy (flip compare) xs
  , map (maybe (error "never: the default of a maybe with two arguments") (+ 1)) [Just 1, Just 2]      -- T5-E1
  , map (Maybe.fromMaybe (error "never: fromMaybe with one argument")) [Just 3]
  ]

texts :: [String]
texts =
  [ show (lookup 2 byFirst, lookup 9 byFirst, List.find (> 5) xs, List.findIndex (> 5) xs, List.elemIndex 8 xs, List.elemIndex 2 xs)
  , show (zip xs "abc", zip3 ys "ab" [True, False], unzip3 [(1 :: Int, True, "x"), (2, False, "y")])
  , show (List.zip4 ys "ab" [True, False] "pq")
  , show (List.group xs, List.groupBy ((==) `on` fst) byFirst, List.group "aabc")
  , show (List.groupBy (\a b -> a < b) [1, 3, 2, 0, 5 :: Int])
  , show (List.maximumBy (compare `on` fst) byFirst, List.minimumBy (compare `on` fst) byFirst)
  , show (and [True, False], or [False, True], and [], List.isPrefixOf [5, 3] xs, List.stripPrefix [5] xs, List.stripPrefix [1] xs)
  , show (Maybe.isJust (Just 1 :: Maybe Int), Maybe.isNothing (Just 'a'), Maybe.listToMaybe xs, Maybe.listToMaybe "", List.uncons ys)
  , show (partitionEithers [Left 'a', Right 'b', Left 'c'], rights [Left 'a', Right 'b'])
  , show (Just 1 <|> Just (2 :: Int), Nothing <|> Just 'a', Just (spin (-1)) <|> spinMaybe 1)
  , show (uncurry (-) (7, 2 :: Int), map (uncurry (+)) (zip xs ys), curry fst 'a' 'b', Tuple.swap ('a', 1 :: Int))
  , show (second (+ 1) ('a', 1 :: Int), first not (True, 'b'), ((+ 1) *** length) (1 :: Int, "abc"), (minimum &&& maximum) xs)
  , show (owned 4 [False], numbered ["one", "two", "three", "four"])
  , show (zip "abc" [5 :: Int ..], zip [0 :: Word16 ..] "ab", List.zipWith3 (\i a b -> i + a + b) [100 ..] xs ys)
  , show (take 3 [7 :: Int ..], take 2 (repeat 'x'), zipWith (++) ("(" : repeat ",") ["a", "b", "c"])
  , show (flip (-) 1 (5 :: Int), map (flip (,) 'k') ys)
  , places xs
  , show (List.mapAccumL (\s c -> (s ++ [c], length s)) "" "abc")
  , show (head "abc", last "abc", init "abc", "abc" !! 1, List.nub "hello", maximum "hello", List.sort "hello", "hello" \\ "lo")
  , show (maximum [(1 :: Int, 'b'), (1, 'c')], List.sortOn snd byFirst)
  , show (Text.breakOn (Text.pack "=>") (Text.pack "a=>b=>c"), Text.breakOn (Text.pack "?") (Text.pack "abc"))
  , show (mappend (xs, "ab") (ys, "c"), (("x", [EQ]), "y") <> (("z", [LT]), ""))
  ]
