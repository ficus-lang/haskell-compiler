-- Loops in IO, in every form: none may need stack, or keep what it has done.
module Loops (run) where

import Control.Exception (IOException, catch, finally, try)
import Control.Monad (foldM, forM, forM_, forever, replicateM_, unless, when)
import System.Exit (ExitCode(..), exitWith)


run :: String -> Int -> IO ()
run which n =
  case which of
    "recursion" -> count n 0 >>= print'
    "local" -> local n
    "forM_" -> forM_ [1 .. n] check >> print' n
    "forM" -> forM [1 .. n] (return . (+ 1)) >>= print' . length
    "foldM" -> foldM (\a b -> return $! a + b) 0 [1 .. n] >>= print'
    "replicateM_" -> replicateM_ n (check 1) >> print' n
    "try" -> tries n 0 >>= print'
    "catch" -> catches n 0 >>= print'
    "finally" -> cleanups n 0 >>= print'
    "case" -> states n Start
    "forever" -> endless n
    "print" -> forM_ [1 .. n] (\_ -> putStr "x") >> putStrLn ""
    _ -> putStrLn "no such loop"


print' :: Int -> IO ()
print' n =
  putStrLn (show n)


check :: Int -> IO ()
check n =
  when (n < 0) $ putStrLn "negative"


count :: Int -> Int -> IO Int
count n acc =
  if n == 0
    then return acc
    else
      do  x <- return (acc + 1)
          unless (x > 0) $ putStrLn "overflow"
          count (n - 1) x


local :: Int -> IO ()
local start =
  go start 0
  where
    go 0 acc = print' acc
    go n acc =
      do  check n
          go (n - 1) (acc + 2)


tries :: Int -> Int -> IO Int
tries 0 acc = return acc
tries n acc =
  do  r <- try (if even n then ioError (userError "even") else return 1)
      case r of
        Left e -> const (tries (n - 1) (acc + 2)) (e :: IOException)
        Right x -> tries (n - 1) (acc + x)


catches :: Int -> Int -> IO Int
catches 0 acc = return acc
catches n acc =
  do  x <- ioError (userError "always") `catch` ignored
      catches (n - 1) (acc + x)
  where
    ignored :: IOException -> IO Int
    ignored _ = return 1


cleanups :: Int -> Int -> IO Int
cleanups 0 acc = return acc
cleanups n acc =
  do  x <- return (acc + 1) `finally` check n
      cleanups (n - 1) x


data State = Start | Middle Int | End


states :: Int -> State -> IO ()
states n state =
  case state of
    Start -> states n (Middle 0)
    Middle k | k >= n -> states n End
             | otherwise -> check k >> states n (Middle (k + 1))
    End -> putStrLn "end"


-- a loop without an argument, which only a failure ends
endless :: Int -> IO ()
endless n =
  do  r <- try (forever (forM_ [1 .. n] check >> ioError (userError "enough")))
      case r of
        Left e -> putStrLn (show (e :: IOException))
        Right () -> return ()
      exitWith (ExitFailure 7)
