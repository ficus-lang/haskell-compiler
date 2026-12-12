module Main (main) where

-- The same calls as Main.fic, on the Haskell originals. Not the harness of section 5: a smoke test of the rules.

import qualified Data.Bag as Bag
import qualified Data.Index as Index
import qualified Data.List as List
import qualified Data.NonEmptyList as NE
import qualified Data.OneOrMore as OneOrMore


main :: IO ()
main = mapM_ putStrLn
  [ ints (Index.indexedMap (\i x -> Index.toMachine i * 100 + x) [7, 8, 9])
  , ints (Index.indexedMap (\i x -> Index.toHuman i + x) [])
  , verified (Index.indexedZipWith (\i a b -> Index.toMachine i + a * b) [1, 2, 3] [4, 5, 6])
  , verified (Index.indexedZipWith (\_ a b -> a + b) [1, 2, 3] [4])
  , verified (Index.indexedZipWith (\_ a b -> a + b) [] [4, 5])
  , ints (map Index.toMachine (List.sort [Index.third, Index.first, Index.next Index.third, Index.second]))
  , order (compare Index.first Index.second) ++ order (compare Index.third Index.third)
  , ints (NE.toList (NE.sortBy (`mod` 10) (NE.List 23 [13, 5, 31, 3, 41])))
  , ints (NE.toList (NE.sortBy (`mod` 10) (NE.List 1 [13, 5, 31, 3, 41])))
  , ints (NE.toList (NE.sortBy negate (NE.singleton 4)))
  , ints (Bag.toList (Bag.fromList (* 2) [1, 2, 3, 4]))
  , ints (Bag.toList (Bag.map (+ 1) (Bag.append (Bag.append (Bag.one 1) Bag.empty) (Bag.append Bag.empty (Bag.one 2)))))
  , ints (Bag.toList (Bag.fromList (* 2) []))
  , ints (OneOrMore.destruct (:) three)
  , ints (OneOrMore.destruct (:) (OneOrMore.map (* 3) three))
  , let (a, b) = OneOrMore.getFirstTwo three (OneOrMore.one 9) in ints [a, b]
  ]
  where
    three = OneOrMore.more (OneOrMore.more (OneOrMore.one 1) (OneOrMore.one 2)) (OneOrMore.one (3 :: Int))
    ints = List.intercalate "," . map (show :: Int -> String)
    verified v = case v of
      Index.LengthMatch xs -> "match " ++ ints xs
      Index.LengthMismatch a b -> "mismatch " ++ ints [a, b]
    order o = case o of { LT -> "LT"; EQ -> "EQ"; GT -> "GT" }
