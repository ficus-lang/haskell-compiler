-- R17 (T5.Equality): comparisons whose types contain values that are equal without having the same form: pieces of byte strings at
-- different places, Maps and Sets whose trees have another shape. Its output must be Haskell's.
module Main (main) where

import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BC
import qualified Data.IntMap as IntMap
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Set as Set


data Entry = Entry BS.ByteString Int
  deriving (Eq, Ord)

data Field = Field { _key :: BS.ByteString, _at :: Int }
  deriving (Eq)

data Table = Table (Map.Map BS.ByteString [BS.ByteString]) | None
  deriving (Eq)

newtype Clause = Clause (Set.Set Int)
  deriving (Eq, Ord)


-- the same bytes at two places of one text, and in a text of their own
text, one, two, three, other :: BS.ByteString
text = BC.pack "key=key;kez"
one = BS.take 3 text
two = BS.take 3 (BS.drop 4 text)
three = BC.pack "key"
other = BS.drop 8 text


-- decided where it is called
same :: Eq a => a -> a -> Bool
same x y = x == y && not (x /= y)

known :: Eq a => a -> [a] -> Bool
known x list = any (same x) list && List.elem x list

highest :: Ord a => [a] -> a
highest list = List.foldl1 max list


up, down :: [Int]
up = range 1 40
down = List.reverse up

range :: Int -> Int -> [Int]
range a b = if a > b then [] else a : range (a + 1) b

-- more than up, and then without the rest
around, rest :: [Int]
around = range (-30) 90
rest = range (-30) 0 ++ range 41 90

names :: [(BS.ByteString, Int)]
names = [(one, 1), (other, 2), (two, 3)]


say :: String -> [Bool] -> IO ()
say name answers = putStrLn (name ++ concatMap (\b -> if b then " True" else " False") answers)

ints :: String -> [Int] -> IO ()
ints name answers = putStrLn (name ++ concatMap (\n -> ' ' : show n) answers)


main :: IO ()
main =
  do  say "==" [one == two, one == three, one == other, one /= two, one /= other]
      say "inside" [Just one == Just two, [one, other] == [two, other], (one, 1 :: Int) == (three, 1), (Left one :: Either BS.ByteString Int) == Left two, Just one /= Just three, [one] == [other]]
      say "elem" [one `elem` [other, two], one `notElem` [other, two], Just one `elem` [Just two], (two, 'a') `elem` [(other, 'a'), (one, 'a')], [one] `notElem` [[two]]]
      say "derived" [Entry one 1 == Entry two 1, Entry one 1 == Entry two 2, Field one 1 == Field three 1, Field one 1 /= Field other 1, Entry one 2 < Entry two 3, Entry one 2 < Entry other 1]
      say "polymorphic" [same one two, same [one] [two], same (Entry one 1) (Entry two 1), known two [other, one], known (Just two) [Nothing, Just one], known other [one]]
      say "highest" [highest [one, other, two] == other, highest [Entry one 1, Entry two 5, Entry three 3] == Entry one 5]
      ints "nub" [length (List.nub [one, two, three, other]), length (List.nub [Just one, Just two, Nothing]), length (List.nub [Entry one 1, Entry two 1])]
      ints "group" (map length (List.group [one, two, other, three]))
      ints "delete" [length (List.delete two [other, one]), length (List.intersect [one, other] [two]), length ([one, other, one] List.\\ [two])]
      ints "elemIndex" [maybe 9 id (List.elemIndex two [other, one]), maybe 9 id (List.elemIndex (Just two) [Just other, Just one])]
      ints "lookup" [maybe 9 id (List.lookup two names), maybe 9 id (List.lookup other names), maybe 9 id (List.lookup (Just two) [(Nothing, 1), (Just one, 2)])]
      ints "prefix" [if List.isPrefixOf [one] [two, other] then 1 else 0, maybe 9 length (List.stripPrefix [one] [two, other])]
      ints "keys" [Map.size (Map.fromList names), maybe 9 id (Map.lookup three (Map.fromList names)), Set.size (Set.fromList [one, two, three, other]), Set.size (Set.fromList [Entry one 1, Entry two 1, Entry two 2])]
      ints "sort" (map snd (List.sort names) ++ map snd (List.sortOn fst names))
      -- trees of another shape
      let a = Map.fromList [ (n, one) | n <- up ]
          b = Map.fromList [ (n, two) | n <- down ]
          c = List.foldl (flip Map.delete) (Map.fromList [ (n, three) | n <- around ]) rest
      say "Map" [a == b, a == c, b == c, a /= b, a == Map.insert 7 other b, a == Map.delete 40 c, compare a b == EQ, compare a (Map.delete 40 c) == GT, a < Map.insert 7 other b]
      say "Map inside" [Just a == Just c, [a] == [b, c], a `elem` [c], same (a, 'x') (b, 'x'), Table (Map.singleton one [two]) == Table (Map.singleton two [three]), Table Map.empty == None]
      let s = Set.fromList up
          t = List.foldl (flip Set.delete) (Set.fromList around) rest
      say "Set" [s == t, s /= t, s == Set.delete 1 t, compare s t == EQ, s < Set.delete 1 t, Set.delete 40 s < t, Clause s == Clause t, Clause s <= Clause t]
      ints "Set of Sets" [Set.size (Set.fromList [s, t, Set.fromList down]), Set.size (Set.fromList [Clause s, Clause t, Clause (Set.delete 3 t)]), length (List.nub [s, t]), length (List.group [s, t, Set.empty])]
      let i = IntMap.fromList [ (n, n) | n <- up ]
          j = IntMap.delete (-5) (IntMap.fromList ((-5, 0) : [ (n, n) | n <- down ]))
      say "IntMap" [i == j, Just i == Just j, i == IntMap.insert (-1) 0 j]
