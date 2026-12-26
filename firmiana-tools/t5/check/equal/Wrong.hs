module Wrong where

-- T5.Equality: comparisons that Firmiana would do in another way than Haskell, or that nobody has looked at. equal.py compares the functions
-- that t5 refuses with the ones marked.

import Data.IORef (IORef)
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Sequence as Seq
import qualified Data.Array as Array

data Number = Number String Double
  deriving (Eq)

data Tree f = Tree (f Int)


-- refused: a NaN is not equal to itself, the value around it is
numbers :: Maybe Double -> Maybe Double -> Bool
numbers a b = a == b


-- refused: through the fields of a type
derived :: Number -> [Number] -> Bool
derived a list = a `elem` list


-- refused: the queue is two lists
queue :: Seq.Seq Int -> Seq.Seq Int -> Bool
queue a b = a == b


-- refused
array :: Array.Array Int Int -> Array.Array Int Int -> Bool
array a b = a == b


-- refused: the place, not the value
cell :: IORef Int -> IORef Int -> Bool
cell a b = a == b


-- refused: Ok comes before Err
either' :: [Either Int Int] -> [Either Int Int]
either' list = List.sort list


-- refused: by a function of this module
largest :: Either Int Int -> Either Int Int -> Either Int Int
largest a b = greater a b


-- refused: the keys of a Map
keys :: Either Int Int -> Map.Map (Either Int Int) Int -> Maybe Int
keys k m = Map.lookup k m


-- refused: in a local function, without an argument
within :: [Number] -> [Number]
within list =
  let once = List.nub in
  once list


-- refused: what f is, only the callers know, and not as a type of Firmiana
unknown :: (Eq (f Int)) => Tree f -> Tree f -> Bool
unknown (Tree a) (Tree b) = a == b


-- decided by the callers
greater :: Ord a => a -> a -> a
greater a b = if a < b then b else a


-- only what is compared counts
first :: (Int, Double) -> (Int, Double) -> Bool
first a b = fst a == fst b


-- for `==` the order of the constructors says nothing
plain :: Either Int String -> Either Int String -> Bool
plain a b = a == b
