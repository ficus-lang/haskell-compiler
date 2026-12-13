module Main where

-- Reads of a cell between writes, the same steps as Main.fic. The values show whether a read was moved across a write, whether two
-- reads were made one, and whether one was left out.

import Data.IORef
import System.IO.Unsafe (unsafePerformIO)


one, two :: IORef Int
one = unsafePerformIO (newIORef 1)
{-# NOINLINE one #-}
two = unsafePerformIO (newIORef 1)
{-# NOINLINE two #-}


main :: IO ()
main =
  mapM_ (>>= putStrLn) [around, unused, again, swap, loop 1000 0, pairs, texts, functions, inner, choice, modified]


around :: IO String
around =
  do  a <- readIORef one
      writeIORef one 2
      b <- readIORef one
      writeIORef one 3
      c <- readIORef one
      return ("around " ++ show [a, b, c])


unused :: IO String
unused =
  do  _ <- readIORef one
      writeIORef one 10
      _ <- readIORef one
      a <- readIORef one
      writeIORef one 11
      return ("unused " ++ show [a])


-- one action, run three times
again :: IO String
again =
  do  let get = readIORef one
          next = modifyIORef' one (+ 1)
      a <- get
      next
      b <- get
      next
      c <- get
      return ("again " ++ show [a, b, c])


swap :: IO String
swap =
  do  writeIORef two 5
      a <- readIORef one
      b <- readIORef two
      writeIORef one b
      writeIORef two a
      c <- readIORef one
      d <- readIORef two
      return ("swap " ++ show [a, b, c, d])


loop :: Int -> Int -> IO String
loop n seen =
  if n == 0 then do { a <- readIORef one; b <- readIORef two; return ("loop " ++ show [a, b, seen]) } else
  do  a <- readIORef one
      writeIORef two (a + n)
      b <- readIORef two
      writeIORef one (b `mod` 1009)
      c <- readIORef one
      loop (n - 1) (seen + a - c)


pairs :: IO String
pairs =
  do  cell <- newIORef (1 :: Int, "x")
      p <- readIORef cell
      modifyIORef' cell (\(n, s) -> (n + 1, s ++ show n))
      q <- readIORef cell
      return ("pairs " ++ fst' p ++ " " ++ fst' q)
  where fst' (n, s) = show n ++ s


texts :: IO String
texts =
  do  cell <- newIORef ["a"]
      a <- readIORef cell
      writeIORef cell ("b" : a)
      b <- readIORef cell
      writeIORef cell []
      c <- readIORef cell
      return ("texts " ++ concat a ++ "," ++ concat b ++ "," ++ concat c)


functions :: IO String
functions =
  do  cell <- newIORef (+ (1 :: Int))
      f <- readIORef cell
      writeIORef cell (\n -> f n * 2)
      g <- readIORef cell
      return ("functions " ++ show [f 1, g 1])


-- a cell made and written in a step that another step runs
inner :: IO String
inner =
  do  outer <- newIORef =<< newIORef (7 :: Int)
      cell <- readIORef outer
      readIORef outer >>= \c -> writeIORef c 8
      a <- readIORef cell
      writeIORef outer =<< newIORef 9
      b <- readIORef cell
      c <- readIORef outer >>= readIORef
      return ("inner " ++ show [a, b, c])


-- a read that only one branch uses, before a write
choice :: IO String
choice =
  do  a <- readIORef one
      writeIORef one 0
      b <- readIORef one
      return ("choice " ++ (case (b, a) of { (0, n) | n > 0 -> show n; (_, 5) -> "five"; _ -> "none" }))


modified :: IO String
modified =
  do  writeIORef one 20
      old <- atomicModifyIORef' one (\n -> (n + 1, n))
      new <- readIORef one
      twice <- atomicModifyIORef' one (\n -> (n * 2, n * 2))
      end <- readIORef one
      return ("modified " ++ show [old, new, twice, end])
