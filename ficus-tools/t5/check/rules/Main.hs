module Main (main) where

import qualified Data.List as List
import Rules
import System.IO

main :: IO ()
main = do
  hSetEncoding stdout utf8
  putStrLn (List.intercalate "\n" (map (List.intercalate "," . map show) numbers ++ texts))
