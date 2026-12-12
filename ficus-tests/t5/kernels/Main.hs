module Main where

import qualified KernelCases


main :: IO ()
main =
  KernelCases.allLines >>= mapM_ putStrLn
