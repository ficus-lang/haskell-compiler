module Main (main) where

import qualified Data.List as List
import qualified Monads
import qualified NameUse
import qualified Names
import qualified Rules
import qualified Strings
import System.IO

main :: IO ()
main = do
  hSetEncoding stdout utf8
  putStrLn (List.intercalate "\n" (concat
    [ map (List.intercalate "," . map show) ns ++ ts
    | (ns, ts) <- [(Rules.numbers, Rules.texts), (Strings.numbers, Strings.texts), (Monads.numbers, Monads.texts)
                , (Names.numbers, Names.texts), (NameUse.numbers, NameUse.texts)] ]))
