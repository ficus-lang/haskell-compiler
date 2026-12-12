{-# LANGUAGE TemplateHaskell #-}
module Maps (numbers, texts) where

-- R12: Data.Map, Data.Set, Data.IntMap and the project's own Data.Map.Utils: the order of everything, which value is
-- kept, the order of the arguments of a combining function, and laziness.

import qualified Crash
import qualified Data.Foldable as F
import qualified Data.IntMap as IntMap
import qualified Data.IntSet as IntSet
import qualified Data.Map as Map
import qualified Data.Map.Merge.Strict as Map
import qualified Data.Map.Strict as SMap
import qualified Data.Map.Utils as Map
import Data.Map (Map)
import qualified Data.Set as Set
import Data.Set (Set)


-- a key with an order of its own: the length first

newtype Word' = Word' String
  deriving (Eq)

instance Ord Word' where
  compare (Word' a) (Word' b) =
    case compare (length a) (length b) of
      EQ -> compare a b
      o -> o

name :: Word' -> String
name (Word' w) = w

data Colour = Red | Green | Blue Int
  deriving (Eq, Ord)

-- a compared record: its fields in their order, not by name

data Version = Version { _major :: Int, _alpha :: Int }
  deriving (Eq, Ord)

data Home = Home { _package :: String, _module :: String }

instance Eq Home where
  (==) (Home p m) (Home q n) = m == n && p == q

instance Ord Home where
  compare (Home p1 m1) (Home p2 m2) =
    case compare m1 m2 of
      LT -> LT
      EQ -> compare p1 p2
      GT -> GT


ab, cd, big :: Map String Int
ab = Map.fromList [("b", 2), ("a", 1), ("c", 3), ("b", 20)]
cd = Map.fromList [("d", 40), ("c", 30), ("a", 10)]
big = Map.fromList [ (show i, i * i) | i <- [1 .. 60] ]

texts' :: Map String Int -> String
texts' m = concatMap (\(k, v) -> k ++ "=" ++ show v ++ ";") (Map.toList m)

minus :: Int -> Int -> Int
minus a b = a * 2 - b

tag :: String -> Int -> Int -> Int
tag k a b = length k * 1000 + a * 10 + b

folds, combining, shapes, others, utils, keyed :: [String]

folds =
  [ Map.foldr (\v s -> show v ++ "," ++ s) "." ab
  , Map.foldl (\s v -> s ++ "," ++ show v) "." ab
  , Map.foldrWithKey (\k v s -> k ++ show v ++ s) "." ab
  , Map.foldlWithKey (\s k v -> s ++ k ++ show v) "." ab
  , foldr (\v s -> show v ++ "," ++ s) "." ab
  , foldl (\s v -> s ++ "," ++ show v) "." cd
  , F.foldl' (\s v -> s ++ "," ++ show v) "." cd
  , show (sum ab, product ab, maximum cd, minimum cd, length big, null ab, elem 20 ab, any even ab, all even ab)
  , concatMap show ab
  , concat (Map.fromList [(2 :: Int, "two"), (1, "one")])
  , show (F.toList ab, F.find (> 5) cd)
  ]

combining =
  [ texts' (Map.insertWith minus "a" 100 ab)
  , texts' (Map.insertWith minus "z" 100 ab)
  , texts' (SMap.insertWith (flip minus) "a" 100 ab)
  , texts' (Map.insertWithKey tag "a" 7 ab)
  , texts' (Map.fromListWith minus [("x", 1), ("y", 5), ("x", 10), ("x", 100)])
  , show (Map.fromListWith (++) [(1 :: Int, "a"), (2, "b"), (1, "c"), (1, "d")])
  , texts' (Map.fromListWithKey tag [("x", 1), ("y", 5), ("x", 10)])
  , texts' (Map.union ab cd)
  , texts' (Map.union cd ab)
  , texts' (Map.unionWith minus ab cd)
  , texts' (Map.unionWithKey tag ab cd)
  , texts' (Map.unions [ab, cd, Map.singleton "z" 0])
  , texts' (Map.unions (map (\i -> Map.fromList [("k", i), (show i, i)]) [3, 1, 2]))
  , texts' (Map.unionsWith minus [ab, cd, ab])
  , texts' (ab <> cd)
  , texts' (mconcat [cd, ab])
  , texts' (Map.intersection ab cd)
  , texts' (Map.intersectionWith minus ab cd)
  , texts' (Map.intersectionWithKey tag ab cd)
  , texts' (Map.difference ab cd)
  , texts' (ab Map.\\ cd)
  , texts' (Map.withoutKeys ab (Set.fromList ["a", "q"]))
  , texts' (Map.restrictKeys ab (Set.fromList ["a", "q"]))
  ]

shapes =
  [ texts' (Map.map (+ 1) ab)
  , texts' (fmap (* 2) ab)
  , texts' ((+ 3) <$> cd)
  , texts' (Map.mapWithKey (\k v -> length k + v) ab)
  , show (Map.mapMaybe (\v -> if v > 2 then Just (show v) else Nothing) ab)
  , show (Map.mapMaybeWithKey (\k v -> if k < "c" then Just (k, v) else Nothing) ab)
  , show (Map.mapEither (\v -> if v > 2 then Right v else Left (show v)) ab)
  , show (Map.mapAccum (\s v -> (s + v, s)) 0 ab)
  , texts' (Map.filter odd ab)
  , texts' (Map.filterWithKey (\k _ -> k /= "b") ab)
  , show (Map.partition odd ab)
  , show (Map.partitionWithKey (\k v -> k == "a" || v == 3) ab)
  , texts' (Map.mapKeysMonotonic (\k -> k ++ k) ab)
  , texts' (Map.mapKeys (const "x") ab)
  , show (Map.splitLookup "b" ab, Map.splitLookup "bb" ab)
  , texts' (Map.adjust (+ 5) "a" ab) ++ texts' (Map.adjust (+ 5) "q" ab)
  , texts' (Map.alter (fmap (* 3)) "a" ab) ++ texts' (Map.alter (const Nothing) "a" ab) ++ texts' (Map.alter (const (Just 9)) "q" ab)
  , texts' (Map.delete "b" ab) ++ texts' (Map.delete "q" ab)
  ]

others =
  [ show (Map.lookup "a" ab, Map.lookup "q" ab, ab Map.! "c", Map.member "a" ab, Map.notMember "a" ab)
  , show (Map.findWithDefault 7 "q" ab, Map.findWithDefault ($(Crash.crash 'others) "lazy default") "a" ab)
  , show (Map.size ab, Map.null ab, Map.null (Map.empty :: Map Int Int), Map.keys ab, Map.elems ab)
  , show (Map.keysSet ab, Map.lookupMin ab, Map.lookupMax cd, Map.findMin ab, Map.findMax ab)
  , show (Map.lookupMin (Map.empty :: Map Int Int))
  , show (Map.minViewWithKey ab)
  , show (Map.toAscList cd, Map.toDescList cd)
  , show (Map.isSubmapOfBy (<=) (Map.fromList [("a", 1)]) cd, Map.isSubmapOfBy (<=) ab cd)
  , show (Map.fromDistinctAscList [(1 :: Int, 'a'), (2, 'b')], Map.fromDistinctDescList [(2 :: Int, 'a'), (1, 'b')])
  , show (Map.keys (Map.fromList [('b', 1 :: Int), ('a', 2)]))
  , show (ab == Map.fromList [("c", 3), ("a", 1), ("b", 20)], ab == cd, ab /= cd)
  , show (Map.fromSet length (Set.fromList ["ccc", "a"]))
  , show (Map.merge Map.preserveMissing Map.dropMissing (Map.zipWithMatched tag) ab cd)
  , show (Map.merge (Map.mapMissing (\k v -> length k + v)) (Map.mapMaybeMissing (\_ v -> if v > 35 then Just v else Nothing)) (Map.zipWithMaybeMatched (\k a b -> if k == "a" then Nothing else Just (a - b))) ab cd)
  , show (IntMap.lookup 3 ints, IntMap.member 4 ints, IntMap.toList ints, IntSet.member 2 (IntSet.fromList [5, 2]))
  ]
  where ints = IntMap.fromList [(3, "c"), (1, "a"), (3, "cc")]

utils =
  [ show (Map.any even ab, Map.all even ab, Map.and (Map.map (> 0) ab), Map.or (Map.map (> 100) ab), Map.exists "a" 1 ab, Map.exists "a" 2 ab)
  , Map.lookup_ "a" ab "none" show ++ Map.lookup_ "q" ab "none" show
  , show ($(Map.require 'utils) "b" ab id)
  , show (Map.inserts (\a -> [a]) (:) "k" 'x' (Map.inserts (\a -> [a]) (:) "k" 'y' Map.empty))
  , show (Map.toListWith (,) ab, Map.toListWithMaybe (\k v -> if v > 2 then Just k else Nothing) ab)
  , show (Map.fromKeys length ["aa", "b", "aa"], Map.fromValues length ["aa", "b", "cc"])
  , show (Map.mapKeysMonotonicWith (\k v -> k ++ show v) ab)
  , show (Map.intersectionSize ab cd, Map.uniqueKeys (Set.fromList ["a", "z"]) ab)
  , show (Map.invert ab, Map.invertWith length negate ab)
  ]

keyed =
  [ concatMap name (Map.keys (Map.fromList [ (Word' w, ()) | w <- words "ccc b aa z a ab" ]))
  , show (Map.elems (Map.fromList [(Blue 2, 1), (Red, 2 :: Int), (Blue 1, 3), (Green, 4)]))
  , show (Map.elems (Map.fromList [(Version 2 1, 'a'), (Version 1 9, 'b'), (Version 1 2, 'c')]))
  , show (Map.elems (Map.fromList [(Home "z" "A", 'a'), (Home "a" "B", 'b'), (Home "b" "A", 'c')]))
  , show (Map.elems (Map.fromList [((2 :: Int, "b", 'c', 1 :: Int), 'a'), ((1, "z", 'c', 1), 'b'), ((2, "b", 'a', 5), 'c')]))
  , show (Map.toList (Map.fromList [([2, 1], 'a'), ([1, 5 :: Int], 'b'), ([2], 'c')]))
  , show (compare (Version 1 2) (Version 1 3), Version 2 1 > Version 1 9, Home "a" "B" < Home "z" "A", maximum [Version 1 1, Version 1 7] == Version 1 7)
  ]


-- Set

vowels, hello :: Set Char
vowels = Set.fromList "aeiou"
hello = Set.fromList "hello"

sets :: [String]
sets =
  [ show (Set.toList hello, Set.size hello, Set.member 'h' hello, Set.notMember 'h' hello, Set.null hello)
  , Set.toList (Set.union hello vowels) ++ Set.toList (Set.intersection hello vowels) ++ Set.toList (Set.difference hello vowels)
  , show (Set.unions [hello, vowels, Set.singleton 'z'], Set.disjoint hello vowels, Set.isSubsetOf (Set.fromList "he") hello)
  , show (Set.insert 'a' hello, Set.delete 'l' hello, Set.delete 'q' hello)
  , show (Set.map fromEnum hello, Set.filter (> 'h') hello, Set.partition (> 'h') hello)
  , show (Set.split 'h' hello, Set.splitMember 'h' hello, Set.splitMember 'i' hello)
  , Set.foldr (:) "" hello ++ Set.foldl' (flip (:)) "" hello ++ foldr (:) "" hello
  , show (Set.lookupMin hello, Set.findMax hello, Set.minView hello, Set.union (Set.fromList [1, 2 :: Int]) (Set.fromList [5, 6]))
  , show (concatMap show (Set.fromList [3, 1, 2 :: Int]), sum (Set.fromList [3, 1, 2, 3 :: Int]), elem 3 (Set.fromList [3, 1 :: Int]), maximum (Set.fromList [3, 1 :: Int]))
  , show (hello == Set.fromList "olleh", hello <> vowels, mconcat [hello, vowels] == mempty)
  , show (Set.fromDistinctDescList [3, 2, 1 :: Int], Set.toDescList hello)
  ]


-- with effects

positive :: String -> Int -> Either String Int
positive k v = if v > 0 then Right (v * 2) else Left k

count :: Int -> Maybe Int
count v = if v < 100 then Just (v + 1) else Nothing

effects :: [String]
effects =
  [ show (Map.traverseWithKey positive ab)
  , show (Map.traverseWithKey positive (Map.insert "aa" 0 (Map.insert "b" (-1) ab)))
  , show (traverse count ab, traverse count (Map.insert "q" 500 ab))
  , show (mapM count ab, sequenceA (Map.map count cd), sequence (Map.fromList [(1 :: Int, Right 'a'), (2, Left "no"), (3, Left "later")]))
  , show (Map.traverseMaybeWithKey (\k v -> if v > 50 then Nothing else Just (if k == "a" then Nothing else Just v)) ab)
  , show (mapM_ count ab, mapM_ (\c -> if c == 'z' then Left c else Right ()) hello)
  , show (F.foldrM (\v s -> if v == 3 then Nothing else Just (v + s)) 0 ab, F.foldrM (\v s -> Right (show v ++ s) :: Either Int String) "" ab)
  , show (F.foldrM (\x s -> if x < 0 then Left (x, s) else Right (x + s)) 0 [1, -2, 3, -4, 5 :: Int])
  , show (Map.mergeA Map.preserveMissing (Map.traverseMissing (\k v -> if v < 0 then Left k else Right v)) (Map.zipWithAMatched (\k a b -> if a == b then Left k else Right (a + b))) ab cd)
  , show (Map.mergeA (Map.mapMissing (\_ v -> v)) Map.dropMissing (Map.zipWithMaybeAMatched (\k _ _ -> if k == "a" then Left k else Right Nothing)) ab cd)
  , show (Map.fromKeysA (\k -> if k == "" then Nothing else Just (length k)) ["aa", "b"], Map.fromKeysA (\k -> if k == "" then Left 'e' else Right k) ["aa", ""])
  , show (Map.fromSetA (\k -> Just (fromEnum k)) hello)
  , show (Map.traverse_ (\v -> if v == 20 then Left v else Right ()) ab, Map.traverseWithKey_ (\k _ -> if k > "a" then Left k else Right ()) ab)
  , show (Map.foldrWithKeyM (\k v s -> Just (s ++ k ++ show v)) "" ab, Map.foldlWithKeyM (\k v s -> Just (s ++ k ++ show v)) "" ab, Map.foldrM (\v s -> Just (s ++ show v)) "" ab)
  , show (Map.mmap show ab, Map.mmapWithKey (\k v -> [(k, v)]) ab, Map.foldMapWithKey (\k v -> k ++ show v) ab)
  , show (Map.mtraverseWithKey (\k v -> Just [k ++ show v]) ab, Map.mindexedTraverse (\i v -> Just [i * v]) ab, Map.mindexedTraverseWithKey (\i k v -> Just [(i, k, v)]) ab)
  , show (Map.mtraverseWithKey (\k _ -> Just k) (Map.empty :: Map String Int))
  , show (Map.intersectSetWithKeyA (\k v -> Just (k ++ show v)) ab (Set.fromList ["c", "a", "x"]), Map.mintersectWithKey (\k a b -> [(k, a, b)]) ab cd)
  , show (traverse count (1 :: Int, 5), traverse count ('a', 500), fmap (+ 1) ('a', 2 :: Int))
  , show (generic ab, generic' positive ab)
  ]

-- the functor is a variable: the functions are parameters, `*>` too

generic :: Map String Int -> ([Map String String], Either String ())
generic m = (visit (\k v -> [k ++ show v, "-"]) (Map.fromList [("p", 1)]), walk (\k v -> if v == 3 then Left k else Right ()) m)

visit :: Applicative f => (k -> a -> f b) -> Map k a -> f (Map k b)
visit f m = Map.traverseWithKey f m

walk :: Applicative f => (k -> a -> f ()) -> Map k a -> f ()
walk f m = go (Map.toList m)
  where
    go list =
      case list of
        [] -> pure ()
        (k, v) : rest -> f k v *> go rest

generic' :: (Monad m) => (String -> Int -> m Int) -> Map String Int -> m Int
generic' f m = do
  other <- traverse (f "z") m
  Map.foldrWithKeyM (\_ v s -> pure (s + v)) 0 other

crashes :: Int -> String
crashes n =
  if n == 0 then $(Crash.crash 'crashes) "never" else "safe"


numbers :: [[Int]]
numbers =
  [ Map.elems big
  , map (\i -> Map.findWithDefault 0 (show i) big) [1 .. 70 :: Int]
  , Map.elems (Map.filter even (Map.unionWith (-) big (Map.fromList [ (show i, i) | i <- [30 .. 80 :: Int] ])))
  ]

texts :: [String]
texts = concat [folds, combining, shapes, others, utils, keyed, sets, effects, [crashes 1]]
