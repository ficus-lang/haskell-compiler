module Main (main) where

import qualified Chars
import qualified Empty
import qualified Data.List as List
import qualified Lists
import qualified Maps
import qualified Monads
import qualified NameUse
import qualified Names
import qualified Numbers
import qualified Rules
import qualified Strings
import qualified Paths
import qualified Shows
import System.IO

main :: IO ()
main = do
  hSetEncoding stdout utf8
  putStrLn (List.intercalate "\n" (concat
    [ map (List.intercalate "," . map show) ns ++ ts
    | (ns, ts) <- [(Rules.numbers, Rules.texts), (Empty.numbers, Empty.texts), (Strings.numbers, Strings.texts), (Monads.numbers, Monads.texts)
                , (Names.numbers, Names.texts), (NameUse.numbers, NameUse.texts), (Maps.numbers, Maps.texts), (Lists.numbers, Lists.texts)
                , (Numbers.numbers, Numbers.texts), (Chars.numbers, Chars.texts), ([], Paths.paths), ([], Shows.shows_)] ]))
