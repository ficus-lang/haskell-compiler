module Main where

import qualified System.IO as IO

import qualified KernelCases


main :: IO ()
main =
  do  IO.hSetBuffering IO.stdout IO.LineBuffering
      KernelCases.allLines >>= mapM_ putStrLn
