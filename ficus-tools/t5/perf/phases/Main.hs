module Main where

import qualified System.IO as IO

import qualified PhaseCases


main :: IO ()
main =
  do  IO.hSetBuffering IO.stdout IO.LineBuffering
      PhaseCases.run
