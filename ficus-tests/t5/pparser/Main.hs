module Main where

import qualified System.IO as IO

import qualified ParseCases


main :: IO ()
main =
  do  IO.hSetBuffering IO.stdout (IO.BlockBuffering Nothing)
      ParseCases.run
      IO.hFlush IO.stdout
