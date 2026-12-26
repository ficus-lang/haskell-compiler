-- The store of the type checker that the translation uses (Type.Store.Persistent), run by a script of pseudo random steps:
-- points, unions and what `redundant` says, pools with copies that grow, flags, counters, recordings. Type.Store.Mutable gives
-- the same lines in Haskell (check.py compiles this file against either).
module Main (main) where

import Control.Monad (foldM, forM, forM_, when)
import qualified Data.Map.Strict as Map
import System.Environment (getArgs)

import AST.Prim.Name (Name(..))
import Type.Recorder.Key (DefKey(..), Key(..))
import Type.Store.Persistent (M, Point)
import qualified Type.Store.Persistent as Store


main :: IO ()
main =
  do  args <- getArgs
      let n = case args of { [a] -> foldl (\x c -> x * 10 + fromEnum c - 48) 0 a; _ -> 300 }
      mapM_ putStrLn (if n <= 1000 then concat [ Store.run (script seed n) | seed <- [1 .. 5] ] else [Store.run (long n)])


next :: Int -> Int
next seed =
  (seed * 1103515245 + 12345) `mod` 2147483648


script :: Int -> Int -> M Int [String]
script seed n =
  do  points <- forM [1 .. n] Store.fresh
      let table = Map.fromList (zip [0 ..] points)
      (_, out) <- foldM (step table n) (seed, []) [1 .. 3 * n]
      values <- forM points (\p -> (,) <$> Store.get p <*> Store.redundant p)
      links <- forM (zip points (drop 1 points)) (\(p, q) -> Store.equivalent p q)
      pools <- pooled points
      recorded <- recordings points
      flag <- Store.newFlag
      before <- Store.isRaised flag
      Store.raise flag
      after <- Store.isRaised flag
      counter <- Store.newCounter
      counts <- forM "abc" (\c -> (,) c <$> Store.nextCount counter)
      return (reverse out ++ [show values, show links] ++ pools ++ recorded ++ [show (before, after, counts)])


step :: Map.Map Int (Point Int) -> Int -> (Int, [String]) -> Int -> M Int (Int, [String])
step table n (seed, out) i =
  do  let a = next seed
          b = next a
          p = table Map.! (a `div` 8 `mod` n)
          q = table Map.! (b `div` 8 `mod` n)
      case i `mod` 5 of
        0 ->
          do  Store.set p (- i)
              return (b, out)
        1 ->
          do  Store.modify p (+ 1000)
              x <- Store.get p
              return (b, show x : out)
        2 ->
          do  r <- Store.redundant q
              return (b, show r : out)
        _ ->
          do  same <- Store.equivalent p q
              x <- Store.get q
              when (not same || even i) $ Store.union p q (x + i)
              return (b, show (same, x) : out)


pooled :: [Point Int] -> M Int [String]
pooled points =
  do  pools <- Store.newPools 4
      forM_ (zip (cycle' [0, 1, 2, 3]) points) $ \(rank, p) -> Store.modifyPool pools rank (p :)
      Store.growPools pools 3
      -- the ranks that are new have no value before they are written, in the mutable store
      forM_ [4, 5, 6] $ \rank -> Store.writePool pools rank (take (rank - 4) points)
      Store.modifyPool pools 0 (drop 1)
      sizes <- forM [pools] $ \ps ->
        do  count <- Store.poolCount ps
            ranks <- forM [0 .. count - 1] (Store.readPool ps)
            values <- forM ranks (mapM Store.get)
            return (count, map length ranks, map (take 3) values)
      return [show sizes]
  where
    cycle' xs = concat (replicate (length points `div` length xs + 1) xs)


recordings :: [Point Int] -> M Int [String]
recordings points =
  do  recording <- Store.newRecording
      news <- forM (zip [1 ..] (take 20 points)) $ \(i, p) ->
        do  a <- Store.recordNode recording (Key (i `mod` 7) 1 "E:Var") p
            b <- Store.recordDef recording (DefKey (i `mod` 5) 2 (Name "x")) p
            return (a, b)
      nodes <- Store.recordedNodes recording
      defs <- Store.recordedDefs recording
      values <- traverse Store.get nodes
      return [show news, show (Map.toList values), show (Map.size defs)]


-- many steps one after the other: every point joins the first one
long :: Int -> M Int String
long n =
  do  first <- Store.fresh 0
      forM_ [1 .. n] $ \i ->
        do  p <- Store.fresh i
            Store.union first p (i * 2)
      x <- Store.get first
      y <- count n 0
      -- STACK-1: Store.loop, n rounds (a loop in Firmiana: the small stack of the long run holds)
      z <- Store.loop (\(k, acc) ->
             if k == 0
               then return (Right acc)
               else
                 do  p <- Store.fresh k
                     v <- Store.get p
                     return (Left (k - 1, acc + v))) (n, 0)
      return (show (x, y, z))


count :: Int -> Int -> M Int Int
count n acc =
  if n == 0
    then return acc
    else
      do  p <- Store.fresh n
          x <- Store.get p
          count (n - 1) (acc + x)
