{-# LANGUAGE PatternSynonyms #-}
module Monads (numbers, texts) where

-- R9, R10, R11, R18, R22, R25: monads of the library and of the project.

import Control.Monad
import Control.Monad.State
import Data.Foldable (forM_, traverse_, sequenceA_)

import Kinds


-- diverges for n >= 0: what a failure skips must not run

spin :: Int -> Int
spin n = if n < 0 then n else spin (n + 1 - 1)

spinMaybe :: Int -> Maybe Int
spinMaybe n = if n < 0 then Nothing else spinMaybe (n + 1 - 1)

spinEither :: Int -> Either String Int
spinEither n = if n < 0 then Left "" else spinEither (n + 1 - 1)


-- R9: do, in Maybe, Either, the list, State, StateT and the project's monads

half :: Int -> Maybe Int
half n = if even' n then Just (n - n `seq` length (replicate 1 ()) * (quarter n)) else Nothing
  where quarter k = length [ () | (i, _) <- zipWith (,) [1 .. k] (repeat' k), even' i ]
        repeat' k = replicate k ()

even' :: Int -> Bool
even' n = n `elem` [0, 2, 4, 6, 8, 10, 12]

halves :: Int -> Maybe (Int, Int)
halves n =
  do  a <- half n
      let b = a + 1
      c <- half b
      half 2
      _ <- if c > 100 then spinMaybe 1 else Just 0
      return (b, c)

shape :: Maybe (Int, Maybe Int) -> Maybe Int
shape m =
  do  (a, Just b) <- m
      if a > b then return a else Nothing

pairs :: [Int] -> [(Int, Int)]
pairs list =
  do  a <- list
      b <- list
      if a < b then return (a, b) else []

checked :: String -> Int -> Either String Int
checked name n = if n > 9 then Left name else Right (n + 1)

total :: [Int] -> Either String Int
total list =
  do  list' <- traverse (checked "big") list
      when (length list' > 3) (Left "long")
      unless (length list' > 0) $ Left "empty"
      n <- foldM (\acc x -> if x == 5 then Left "five" else Right (acc * 10 + x)) 0 list'
      checked ("total " ++ replicate (length list') '#') 8
      return n

tasks :: Int -> Task [Int]
tasks n =
  do  a <- tick n
      b <- tick 10
      rest <- forM [1 .. 3] (\i -> if b > 50 then failTask "over" else tick i)
      mapM_ tick [5, 5]
      end <- tick 0
      return (a : b : end : rest)


-- R10

combine :: Maybe Int -> Maybe Int -> Maybe Int -> Maybe (Int, Int, Int)
combine a b c = (,,) <$> a <*> b <*> c

applicative :: [Maybe Int]
applicative =
  [ (+ 1) <$> Just 1
  , fmap (* 2) (Just 4)
  , (\a b -> a * 10 + b) <$> Just 1 <*> Just 2
  , (\a b -> a * 10 + b) <$> Nothing <*> spinMaybe 3          -- the second must not run
  , liftM2 (+) Nothing (spinMaybe 4)
  , liftM2 (-) (Just 5) (Just 3)
  , pure (+) <*> Just 3 <*> Just 4
  , 7 <$ Just 'a'
  , Just 'b' *> Just 2
  , Just 1 <* Just 'c'
  , Nothing >> spinMaybe 1
  , Just 4 >>= half
  , half =<< Just 8
  , join (Just (Just 3))
  , (half >=> half) 8
  , ap (Just (+ 2)) (Just 2)
  , fmap fst $ (,) <$> Just 5 <*> Just 'd'          -- T5-E1: `<|` with a `|>` chain on its right
  ]

eithers :: [Either String Int]
eithers =
  [ (+) <$> checked "a" 10 <*> checked "b" 10          -- the first failure wins
  , (+) <$> checked "a" 1 <*> checked "b" 10
  , (+) <$> checked "a" 10 <*> spinEither 1
  , total [1, 2, 3], total [], total [1, 10, 11], total [1, 4], total [1, 1, 1, 1]
  , sequence [Right 'a', Left "x", Left "y"] >>= checked "z" . length
  , checked "q" 3 >>= \n -> checked "r" (n + n)
  ]

-- Applicative collects, Monad stops
checks :: [Check Int Int]
checks =
  [ (+) <$> test 1 <*> test 2
  , (+) <$> test (-1) <*> test (-2)
  , do { a <- test (-1); b <- test (-2); return (a + b) }
  , liftM2 (+) (test (-1)) (test (-2))
  , sum <$> traverse test [1, 2, 3]
  , sum <$> traverse test [1, -2, 3, -4]
  , length <$> sequenceA [test (-5), test (-6)]
  , 5 <$ traverse_ test [-7, 7, -8]
  , do { mapM_ test [3, -9, -10]; return 1 }
  , foldM (\a b -> test (a + b)) 0 [1, 2, -4, -100]
  , test (-1) *> test (-2)
  , test (-1) >> test (-2)
  , test 3 <* test (-2)
  ]
  where
    test n = if n < 0 then Bad [n] else Good n

-- R22

fresh :: State Int Int
fresh =
  do  n <- get
      put (n + 1)
      return n

label :: Tree String -> State Int (Tree (Int, String))
label tree =
  case tree of
    Leaf -> return Leaf
    Node l name r ->
      do  l1 <- label l
          n <- fresh
          r1 <- label r
          return (Node l1 (n, name) r1)

counters :: State (Int, [Int]) Int
counters =
  do  modify (\(n, log) -> (n + 1, log))
      forM_ [1, 2, 3] $ \i -> modify (\(n, log) -> (n + i, i : log))
      n <- gets fst
      when (n > 3) $ modify (\(m, log) -> (m, 99 : log))
      xs <- forM [10, 20] $ \i -> state (\(m, log) -> (m + i, (m + 1, log)))
      total' <- foldM (\acc x -> do { (m, _) <- get; return (acc + x + m) }) 0 xs
      replicateSteps 3
      return total'
  where
    replicateSteps :: Int -> State (Int, [Int]) ()
    replicateSteps k =
      if k == 0 then return () else do
        modify (\(m, log) -> (m, k : log))
        replicateSteps (k - 1)

countdown :: Int -> State Int ()
countdown n = if n == 0 then return () else do { modify (+ 1); countdown (n - 1) }

guarded :: Int -> StateT Int (Either String) Int
guarded n =
  do  before <- get
      put (before + n)
      m <- lift (checked "lifted" n)
      modify (* 2)
      when (before > 5) $ lift (Left "before")
      forM_ [1, 2] $ \i -> modify (+ i)
      gets (+ m)


-- R18 at several monads

grow :: Tree Int
grow = Node (Node Leaf 1 Leaf) 2 (Node Leaf 3 (Node Leaf 4 Leaf))

flat :: Tree Int -> [Int]
flat = collect (\a -> [a])

treeTest :: Int -> Tree Int -> Maybe (Tree Int)
treeTest limit = traverseTree (\a -> if a > limit then Nothing else Just (a * 2))

generics :: [[Int]]
generics =
  [ maybe [] flat (treeTest 9 grow), maybe [] flat (treeTest 3 grow)
  , flat (evalState (traverseTree (\a -> do { n <- fresh; return (n * 10 + a) }) grow) 5)
  , either (\s -> [length s]) flat (traverseTree (checked "generic") grow)
  , either (\s -> [length s]) (\(t, n) -> n : flat t) (runTask (traverseTree tick grow))
  , maybe [] id (walk (\n -> if n > 20 then Nothing else Just (n + 1)) 0 [1, 2, 3])
  , maybe [0] id (walk (\n -> if n > 4 then Nothing else Just (n + 1)) 0 [1, 2, 3])
  , (\((a, b), s) -> s : a ++ b) (runState (twice (\n -> do { modify (+ n); return n }) [1, 2]) 0)
  , (\(n, s) -> [n, s]) (runState (every (\n -> modify (+ n)) [Many 1 [2, 3], Many 4 []]) 100)
  , maybe [] id (indexed (\i a -> if a == 0 then Nothing else Just (i * a)) [5, 6, 7])
  , flat (fmap (+ 1) grow)
  ]


-- R25: Foldable and Traversable types of the project

many :: [[Int]]
many =
  [ [sum numbers', length numbers', foldr (-) 0 numbers', if any (> 4) numbers' then 1 else 0, if 3 `elem` numbers' then 1 else 0]
  , foldr (:) [] (fmap (+ 1) numbers')
  , either (const []) (foldr (:) []) (traverse (checked "many") numbers')
  , maybe [] (foldr (:) []) (mapM half numbers')
  , foldr (:) [] (evalState (traverse (\a -> do { n <- fresh; return (n + a) }) numbers') 100)
  , either (: []) (foldr (:) []) (sequence (Many (Right 1) [Right 2, Right 3]))
  , either (: []) (foldr (:) []) (sequence (Many (Right 1) [Left 7, Left 8]))
  ]
  where numbers' = Many 3 [4, 5]


-- pattern synonyms of another module

level :: Level -> Int
level l =
  case l of
    Low -> 1
    Mid -> 2
    High -> 3

range :: Maybe (Int, Int) -> Int
range m =
  case m of
    Range 1 b -> b
    Range a b | a > b -> a - b
    Range _ _ -> 0
    Nothing -> -1


numbers :: [[Int]]
numbers =
  [ [ maybe 0 (\(b, c) -> b * 100 + c) (halves n) | n <- [1, 2, 4, 6, 10] ]
  , [ maybe 0 id (shape m) | m <- [Nothing, Just (1, Nothing), Just (3, Just 2), Just (2, Just 3)] ]
  , [ a * 10 + b | (a, b) <- pairs [3, 1, 2] ]
  , map (maybe (-1) id) applicative
  , maybe [] (\(a, b, c) -> [a, b, c]) (combine (Just 1) (Just 2) (Just 3))
  , (case runTask (tasks 1) of { Right (xs, n) -> n : xs; Left _ -> [] })
  , fst (runState (label' 7) 7) : snd (runState (label' 7) 7) : []
  , (\(a, (n, log)) -> a : n : log) (runState counters (0, []))
  , [execState (countdown 200000) 5, evalState fresh 3]
  , [ level Low, level Mid, level High, level (levelOf 2), level (levelOf 9) ]
  , map range [Nothing, Range 1 9, Range 7 2, Just (2, 7)]
  , [ if High == levelOf 4 then 1 else 0 ]
  ]
  ++ [ (case c of { Good a -> [1, a]; Bad es -> 0 : es }) | c <- checks ]
  ++ generics ++ many
  where
    label' :: Int -> State Int Int
    label' n = fmap length (forM [1 .. n] (const fresh))


texts :: [String]
texts =
  map (either ("left " ++) (\n -> "right " ++ replicate n '.')) (take 8 eithers)
  ++ [ either ("left " ++) (\n -> "right " ++ replicate n '.') e | e <- drop 8 eithers ]
  ++ [ either id (const "done") (runTask (tasks 60)) ]
  ++ [ concatMap (\(n, s) -> replicate n '-' ++ s) (collect (\a -> [a]) (evalState (label (Node (Node Leaf "a" Leaf) "b" (Node Leaf "c" Leaf))) 1)) ]
  ++ [ either id (\(a, s) -> replicate a 'a' ++ replicate s 's') (runStateT (guarded n) s0) | (n, s0) <- [(1, 2), (10, 2), (1, 6)] ]
