module Main where

import qualified System.IO as IO

import qualified ResultCases


main :: IO ()
main =
  do  IO.hSetBuffering IO.stdout IO.LineBuffering
      ResultCases.run
