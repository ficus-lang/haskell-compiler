{-# LANGUAGE BangPatterns #-}
module Rules (numbers, texts) where

-- One use of every implemented rule, with the cases that a naive translation gets wrong. `numbers` and `texts` are
-- printed by the Haskell and by the Firmiana program (check.py).

import qualified Data.List as List
import Data.Maybe (fromMaybe)


-- R1: primes, keywords, an underscore

go :: Int -> Int
go n = go' (n + 1)

go' :: Int -> Int
go' port = let alias = port * 2 in go'' alias

go'' :: Int -> Int
go'' _effect = _effect + 1

go_1 :: Int -> Int
go_1 n = n - 1


-- R2, R3, R4: newtype, record data, positional and field patterns, update

newtype Wrapped = Wrapped Int
  deriving (Eq, Ord)

data Point = Point { _x :: Int, _y :: !Int, _type :: Bool }

data Line = Line { _from :: Point, _to :: Point }

data Shape
  = Circle { _radius :: Int }
  | Box Int Int
  | Empty

data Tree = Tree { _value :: Int, _children :: [Tree] }

mirror :: Point -> Point
mirror (Point a b t) = Point b a (not t)

lengthOf :: Line -> Int
lengthOf (Line (Point a b _) to@Point { _x = c }) = abs (c - a) + abs (_y to - b)

shift :: Int -> Point -> Point
shift d p = (mirror p) { _x = _x p + d, _type = True }

area :: Shape -> Int
area shape =
  case shape of
    Circle r -> 3 * r * r
    Box w h | w == h -> w * w
    Box w h -> w * h
    Empty -> 0

total :: Tree -> Int
total (Tree v kids) = v + sum (map total kids)

bump :: Tree -> Tree
bump t = t { _value = _value t + 1 }


-- R5, R6: equations, guards, fall through

classify :: Int -> [Int] -> Int
classify 0 _ = 0
classify n [] | n < 0 = -1
classify n (y:_)
  | n == y = 1
  | Just z <- doubled n, z > 10 = z
classify _ [_, b] = b
classify n ys
  | even' n = 100
  | otherwise = length ys

doubled :: Int -> Maybe Int
doubled n = if n < 0 then Nothing else Just (n * 10)

even' :: Int -> Bool
even' n = List.elem n [0, 2, 4, 6, 8]

five :: Maybe Int -> Maybe Int -> Maybe Int -> Maybe Int -> [Int] -> Int
five (Just a) _ _ (Just d) [] = a + d
five _ (Just b) Nothing _ (x:_) | x > b = x
five Nothing Nothing Nothing Nothing _ = 7
five _ _ c _ xs = fromMaybe 9 c + length xs

samePattern :: Maybe Int -> Int
samePattern m =
  case m of
    Just a | a > 10 -> 1
    Just b | b > 5 -> 2 + b
    Just c -> 3 * c
    Nothing -> 4


isBox :: Shape -> Int
isBox shape = case shape of { Box {} -> 1; Circle {} -> 2; Empty -> 0 }


-- R7: what Haskell does not evaluate must not run. `forever' diverges.

forever' :: Int -> Int
forever' n = if n < 0 then n else forever' (n + 1 - 1)

lazyWhere :: Int -> Int
lazyWhere n
  | n == 0 = 0
  | n == 1 = small
  | n == 2 = diverges
  | n == 3 = small + 1
  | otherwise = n
  where
    diverges = forever' n
    small = diverges' 5
    diverges' k = if n == 1 || n == 3 then k else forever' k

lazyDefault :: Int -> Maybe Int -> Int
lazyDefault n m = fromMaybe (forever' n) m + maybe (forever' n) (+ 1) m

lazyCase :: Int -> Int
lazyCase n =
  case forever' n of
    never -> if n > 0 then n else never

-- needed on the first and the last path only, and too large to repeat
lazyLarge :: Int -> Int
lazyLarge n =
  let large = forever' (n + 1) + forever' (n + 2) + forever' (n + 3) + forever' (n + 4) + forever' (n + 5)
  in if n < -100 then large else if n < 1000 then n else large


-- R8, R19: operators, sections, composition, strictness

operators :: Int -> [Int]
operators n =
  [ 1 + n * 2 - 3
  , (subtract' 1 . (* 2)) n
  , (`subtract'` 10) n
  , (10 `subtract'`) n
  , negate $ abs $ n - 20
  , - n + 1
  , let !k = n + 1 in k `seq` k * 2
  , length $ filter (> 2) . map (+ 1) $ [n, 2, 3]
  , if n > 1 && n < 5 || n == 9 then 1 else 0
  ]

subtract' :: Int -> Int -> Int
subtract' a b = b - a

shadow :: Int -> Int
shadow x = (\y -> let z = y in (\y' -> y' + x) z) (x + inner x)
  where
    inner :: Int -> Int
    inner n = case Just n of { Just go -> go * 2; Nothing -> 0 }


-- R17: derived and written orderings

data Suit = Clubs | Hearts | Spades Int
  deriving (Eq, Ord)

newtype Down = Down Int
  deriving (Eq)

instance Ord Down where
  compare (Down a) (Down b) = compare b a

suits :: [Int]
suits = map number (List.sort [Spades 2, Hearts, Spades 1, Clubs, Hearts])
  where
    number s = case s of { Clubs -> 0; Hearts -> 1; Spades n -> 10 + n }

downs :: [Int]
downs = [ n | Down n <- List.sort [Down 1, Down 3, Down 2] ]


-- R20: comprehensions, ranges, zips with an infinite list

comprehensions :: [[Int]]
comprehensions =
  [ [ x * y | x <- [1 .. 3], y <- [x .. 3], x /= y ]
  , [ a | Just a <- [Just 1, Nothing, Just 3] ]
  , [ a + b | (a, b) <- zip [5 ..] [10, 20, 30], let c = a + b, c > 16 ]
  , zipWith (\i x -> i * x) [0 ..] [7, 8, 9]
  , [ i + x | (i, x) <- zip [0 ..] [7, 8, 9] ]
  , [5 .. 1]
  ]


-- R21: Either

halve :: Int -> Either Int Int
halve n = if n `List.elem` [2, 4, 6] then Right (List.length [ () | _ <- [1 .. n] ]) else Left n

halves :: [Int]
halves = map (either negate (+ 100) . halve) [1, 2, 3, 4]


numbers :: [[Int]]
numbers =
  [ [go 3, go_1 3]
  , [ n | Wrapped n <- List.sort [Wrapped 3, Wrapped 1, Wrapped 2] ]
  , [lengthOf (Line (Point 1 2 True) (Point 5 9 False)), _x (shift 4 (Point 1 2 False)), _y (shift 4 (Point 1 2 False))]
  , map area [Circle 2, Box 3 3, Box 2 5, Empty, Circle { _radius = 1 }]
  , [total (bump (Tree 1 [Tree 2 [], bump (Tree 3 [Tree 4 []])]))]
  , [ classify n ys | n <- [0, -5, 1, 2, 3, 4], ys <- [[], [1], [2, 8], [3, 9, 9]], n /= 3 || not (null ys) ]
  , [ five a b c d xs | a <- [Just 1, Nothing], b <- [Just 2, Nothing], c <- [Just 3, Nothing], d <- [Just 4, Nothing], xs <- [[], [1], [5, 6]] ]
  , map isBox [Box 1 2, Circle 3, Empty]
  , map samePattern [Nothing, Just 11, Just 7, Just 2]
  , map lazyWhere [0, 1, 3, 4]
  , [lazyDefault 1 (Just 5), lazyCase 8, lazyLarge 5]
  , operators 3
  , operators 9
  , [shadow 4]
  , suits
  , downs
  , halves
  ] ++ comprehensions


texts :: [String]
texts =
  [ "quote \" backslash \\ tab \t newline \n unicode \233 \8364 \128512"
  , "joined " ++ List.intercalate ", " ["a", "b"] ++ (if null "" then "!" else "?")
  , if "abc" `List.isPrefixOf` "abcd" then "prefix" else "no prefix"
  ]
