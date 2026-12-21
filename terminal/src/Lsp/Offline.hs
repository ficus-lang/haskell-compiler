module Lsp.Offline
  ( prepare
  , advise
  )
  where

-- L6 (docs/notes/L5.md): a check of `ficus lsp` downloads nothing and leaves ficus.lock as it is.

import qualified System.Directory as Dir

import qualified Ficus.Flags as Flags
import qualified Ficus.GitPackages as GitPackages
import qualified Lsp.Rules as Rules
import qualified Root as R


-- | sets the process offline; True for a Ficus project: only there `make` takes --offline and --locked
prepare :: IO Bool
prepare =
  do  Flags.setOffline True
      maybeRoot <- R.findRoot
      maybe (return False) GitPackages.isFicusProject maybeRoot


-- | A report that says that a package is not there (`make` offline) becomes one that says what to do, on the project file
advise :: FilePath -> [Rules.FileReport] -> IO [Rules.FileReport]
advise root reports =
  if any missing reports
    then
      do  ficus <- Dir.doesFileExist (root ++ "/ficus.json")
          let file = root ++ (if ficus then "/ficus.json" else "/elm.json")
          return [ Rules.FileReport (Just file) [ Rules.Problem "PACKAGE NOT IN THE CACHE" (Rules.Span 1 1 1 1) advice ] ]
    else
      return reports


missing :: Rules.FileReport -> Bool
missing (Rules.FileReport _ problems) =
  any (\(Rules.Problem title _ _) -> title `elem` [ "TROUBLE VERIFYING DEPENDENCIES", "NOT IN THE CACHE", "NOT IN FICUS.LOCK" ]) problems


advice :: [Char]
advice =
  "A package that this project needs is not in the package cache or not in ficus.lock. The language server downloads nothing\
  \ and does not change ficus.lock while you edit: run `ficus make` or `ficus install` once, then save a file."
