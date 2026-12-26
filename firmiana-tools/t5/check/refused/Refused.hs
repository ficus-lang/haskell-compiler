module Refused where

-- T5.Endless: what Firmiana could not finish, and what looks like it. check.py compares the names that t5 refuses with the ones marked.

data Level = Level String Level

data Tree = Leaf Int | Node Tree Tree

data Later = Later (() -> Later)


-- refused: each level is computed for the one before it
makeLevel :: Int -> String -> Level
makeLevel n tabs =
  let deeper = if n <= length tabs then tabs else tabs ++ tabs in
  Level (take n deeper) (makeLevel (n + 1) deeper)


-- refused: the two call each other on every path
ping :: Int -> Level
ping n = if n > 0 then Level "a" (pong n) else Level "b" (pong (n + 1))


-- refused
pong :: Int -> Level
pong n = case n of
  0 -> ping 1
  _ -> Level "c" (ping (n - 1))


-- refused: in a local function
inner :: Int -> Level
inner n =
  let go k = Level (show k) (go (k + n)) in
  go 0


-- Haskell does not finish it either
spin :: Int -> Int
spin n = spin (n + 1)


-- it only calls one
first :: Int -> String
first n = case makeLevel n "x" of Level s _ -> s


-- a path without a call
build :: Int -> Tree
build n = if n <= 0 then Leaf 0 else Node (build (n - 1)) (build (n - 1))


-- the call waits in a function
later :: Int -> Later
later n = Later (\_ -> later (n + 1))


-- the rest of an action
count :: Int -> IO ()
count n =
  do  putStrLn (show n)
      count (n + 1)


-- the rest of a Maybe may not run
down :: (Int -> Maybe Int) -> Int -> Maybe Int
down f n =
  do  m <- f n
      down f m
