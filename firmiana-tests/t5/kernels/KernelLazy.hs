{-# OPTIONS_GHC -fno-cse -fno-full-laziness #-}
module KernelLazy where

-- T5-rules4. R28: what Haskell computes only where it is used. Each line ends with the number of calls of `tick`, so a value that is
-- computed too early, twice or not at all shows (so GHC must not share calls by itself). And R24: cells (Data.IORef).
--
-- Not here, because Firmiana computes it and Haskell does not: what a list, a tuple or a constructor holds; the argument of a function
-- that was passed as a value; and what only a function uses that never runs, unless it may crash.

import Control.Monad (forM_, when)
import qualified Control.Monad.State.Strict as State
import Data.IORef
import qualified Data.Map as Map
import System.IO.Unsafe (unsafePerformIO)

import Counter (tick, ticks)


lazyLines :: IO [String]
lazyLines =
  do  delays <- mapM (uncurry measured) (zip [1 ..] delayCases)
      cells <- cellLines
      return (map ("R28 " ++) delays ++ map ("cell " ++) cells)


measured :: Int -> (Int -> String) -> IO String
measured i run =
  do  before <- ticks i
      let line = run i
      after <- if length line < 0 then return (-1) else ticks (i + 1000)
      return (show i ++ " " ++ line ++ " computed " ++ show (after - before))


-- work that grows with its argument, counted once
costly :: Int -> Int
costly n =
  if n <= 0 then tick (n + 1) else 1 + costly (n - 1)


-- never ends
endless :: Int -> Int
endless n =
  if n == 0 then endless 2 else endless (n - 1)



-- FUNCTIONS WHOSE PARAMETER SOME PATHS DO NOT USE


-- used once at most: () -> a
guarded :: Bool -> Int -> Int
guarded on x =
  if on then x + 1 else 0


-- used twice on one path: Lazy a
twice :: Bool -> Int -> Int
twice on x =
  if on then (if x > 100 then x else x * 2) + x else 0


-- used in every round, or never
rounds :: Int -> Int -> Int
rounds n x =
  if n <= 0 then 0 else x + rounds (n - 1) x


-- in a function that runs often
shifted :: Int -> [Int] -> [Int]
shifted x ns =
  map (\n -> n + x) ns


-- passes it on to two others, so at most one of them computes it; `on` twice
onward :: Int -> Int -> Int
onward n x =
  case n of
    0 -> guarded True x
    1 -> twice True x
    2 -> guarded False x
    _ -> n


-- both parameters, and one that is made from the other
pair :: Bool -> Int -> Int -> Int
pair on x y =
  if on then twice (y > 3) (x + y) else 7


-- the accumulator of a long loop stays strict: no stack as deep as the loop is long
total :: Int -> Int -> Int
total n acc =
  if n <= 0 then (if n < 0 then 0 else acc) else total (n - 1) (acc + costly (n `mod` 3))


action :: Bool -> Int -> State.State Int Int
action on x =
  do  State.modify (+ 1)
      if on then return (x * 2) else State.get


apply :: (Bool -> Int -> Int) -> Bool -> Int -> Int
apply f on x =
  f on x


-- a record update of a delayed record, on two paths and in a function
data Sizes = Sizes { _width :: Int, _height :: Int } deriving (Show)

resized :: Int -> Sizes -> [Sizes]
resized n s =
  if n > 2 then [s { _width = _width s + n }, s] else if n > 1 then map (\k -> s { _height = k }) [1, 2] else []

sizesOf :: Int -> Sizes
sizesOf n =
  if n <= 0 then Sizes (tick n) 2 else (sizesOf (n - 1)) { _height = n }


data Choice = Choice { _pick :: Bool -> Int -> Int, _label :: String }



-- CASES


delayCases :: [Int -> String]
delayCases =
  [ \i -> show (guarded (i < 0) (costly i))
  , \i -> show (guarded (i > 0) (costly i))
  -- an argument that would stop the program, and one that would not end
  , \i -> show (guarded (i < 0) (head (drop 5 [i])))
  , \i -> show (guarded (i < 0) (error ("not needed " ++ show i)))
  , \i -> show (guarded (i < 0) (endless i))
  , \i -> show (twice (i < 0) (Map.fromList [(1, i)] Map.! i))
  -- used twice, computed once
  , \i -> show (twice (i > 0) (costly i))
  , \i -> show (twice (i < 0) (costly i))
  , \i -> show (rounds 5 (costly i), rounds 0 (costly i), rounds 0 (endless i))
  , \i -> show (shifted (costly i) [1, 2, 3], shifted (head (drop 5 [i])) [])
  , \i -> show (map (\n -> onward n (costly i)) [0, 1], map (\n -> onward n (endless i)) [2, 3])
  , \i -> show (pair (i > 0) (costly i) (costly (i + 1)), pair (i < 0) (costly i) (endless i))
  -- such functions as values
  , \i -> show (zipWith guarded [False, True] [endless' i, costly i])
  , \i -> show (apply guarded (i > 0) (costly i), apply twice (i > 0) (costly i))
  , \i -> show (map (twice (i > 0)) [costly i, costly 2])
  , \i -> show (map (\c -> _label c ++ show (_pick c (i > 0) (costly i))) [Choice guarded "g", Choice twice "t", Choice (\_ x -> x) "x"])
  , \i -> show (State.runState (action (i > 0) (costly i)) 5, State.runState (action (i < 0) (endless i)) 5)
  , \i -> show (foldr (\n r -> guarded (n > 1) (costly n) + r) 0 [0 .. i `mod` 4])
  , \i -> show (total 100000 i)
  , letBranch, letLambda, letPair, letGroup, letRecursion, letPartial, letLocal
  , \i -> show (map _width (resized i (sizesOf i)), map (\z -> _width z + _height z) (resized 2 (sizesOf i)), map _width (resized 0 (sizesOf i)))
  ]


-- as `endless`, for a place that computes it: it ends
endless' :: Int -> Int
endless' i = if i > 0 then i else endless i


letBranch :: Int -> String
letBranch i =
  let a = costly i
      b = head (drop 9 [i])
      c = endless i
  in if i > 0 then show a else if i < -5 then show (b + c) else show (b - c)


letLambda :: Int -> String
letLambda i =
  let a = costly i
      b = endless i
  in show (map (\n -> if n > 0 then a + n else if n < -5 then b else 0) [0, 1, 2, 3])


letPair :: Int -> String
letPair i =
  let (q, r) = (costly i + 40) `quotRem` 7
      (s, t) = head (drop i [(i, i)])
  in if i > 0 then show (q * 10 + r) ++ show q else show (s + t)


-- one value needs the other
letGroup :: Int -> String
letGroup i =
  let a = costly i
      b = a + costly 3
      c = b * endless i
  in case i `mod` 3 of
      0 -> show a
      1 -> show b
      _ -> if i < 0 then show c else show (a + b)


letRecursion :: Int -> String
letRecursion i =
  let go n =
        let rest = go (n - 1)
        in if n <= 0 then tick n else if n == 3 then 30 else n + rest
  in show (go (i `mod` 2 + 5), go 2)


letPartial :: Int -> String
letPartial i =
  let a = costly i
      f = twice (i > 0) a
      g = guarded (i < 0)
  in show (f, g i, map g [1, 2])


-- a local function with such a parameter, also as a value
letLocal :: Int -> String
letLocal i =
  let pick on x = if on then x * x else i
  in show (pick (i > 0) (costly i), pick (i < 0) (endless i), zipWith pick [True, True] [costly 4, costly 5])



-- CELLS


-- two cells with the same start
globalA :: IORef Int
globalA = unsafePerformIO (newIORef 7)
{-# NOINLINE globalA #-}

globalB :: IORef Int
globalB = unsafePerformIO (newIORef 7)
{-# NOINLINE globalB #-}


-- as Firmiana.Flags.firmianaChecks: a value that reads a cell, written before its first use
settingCell :: IORef Bool
settingCell = unsafePerformIO (newIORef False)
{-# NOINLINE settingCell #-}

setting :: Bool
setting = unsafePerformIO (readIORef settingCell)
{-# NOINLINE setting #-}


cellLines :: IO [String]
cellLines =
  do  writeIORef settingCell True
      a <- newIORef (1 :: Int)
      b <- newIORef (1 :: Int)
      writeIORef a 5
      x <- readIORef a
      y <- readIORef b
      modifyIORef a (+ 10)
      modifyIORef' a (* 2)
      z <- readIORef a
      old <- atomicModifyIORef' a (\n -> (n + 1, show n))
      new <- readIORef a
      -- a value read before a write is not changed by it
      texts <- newIORef ["one"]
      before <- readIORef texts
      modifyIORef texts ("two" :)
      after <- readIORef texts
      forM_ [1 .. 1000] (\n -> modifyIORef' b (+ n))
      sum1000 <- readIORef b
      -- a cell in a cell, and a cell of functions
      inner <- newIORef a
      readIORef inner >>= \c -> writeIORef c 100
      viaInner <- readIORef a
      function <- newIORef (+ (1 :: Int))
      modifyIORef function (\f n -> f (f n))
      composed <- fmap ($ 5) (readIORef function)
      table <- newIORef Map.empty
      forM_ [3, 1, 2 :: Int] (\k -> modifyIORef table (Map.insert k (show k)))
      entries <- fmap Map.toList (readIORef table)
      writeIORef globalA 8
      ga <- readIORef globalA
      gb <- readIORef globalB
      when setting (modifyIORef globalB (+ 1))
      gb' <- readIORef globalB
      return
        [ show (x, y, z), show (old, new), show (before, after), show sum1000, show viaInner, show composed, show entries, show (ga, gb, gb'), show setting ]
