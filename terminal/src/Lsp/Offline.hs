module Lsp.Offline
  ( prepare
  , advise
  )
  where

-- L6 (docs/notes/L5.md): a check of `fmn lsp` downloads nothing and leaves firmiana.lock as it is.

import qualified System.Directory as Dir

import qualified Firmiana.Flags as Flags
import qualified Firmiana.GitPackages as GitPackages
import qualified Lsp.Rules as Rules
import qualified Root as R


-- | sets the process offline; True for a Firmiana project: only there `make` takes --offline and --locked
prepare :: IO Bool
prepare =
  do  Flags.setOffline True
      maybeRoot <- R.findRoot
      maybe (return False) GitPackages.isFirmianaProject maybeRoot


-- | A report that says that a package is not there (`make` offline) becomes one that says what to do, on the project file
advise :: FilePath -> [Rules.FileReport] -> IO [Rules.FileReport]
advise root reports =
  if any missing reports
    then
      do  firmiana <- Dir.doesFileExist (root ++ "/firmiana.json")
          let file = root ++ (if firmiana then "/firmiana.json" else "/elm.json")
          return [ Rules.FileReport (Just file) [ Rules.Problem "PACKAGE NOT IN THE CACHE" (Rules.Span 1 1 1 1) advice ] ]
    else
      return reports


missing :: Rules.FileReport -> Bool
missing (Rules.FileReport _ problems) =
  any (\(Rules.Problem title _ _) -> title `elem` [ "TROUBLE VERIFYING DEPENDENCIES", "NOT IN THE CACHE", "NOT IN FIRMIANA.LOCK" ]) problems


advice :: [Char]
advice =
  "A package that this project needs is not in the package cache or not in firmiana.lock. The language server downloads nothing\
  \ and does not change firmiana.lock while you edit: run `fmn make` or `fmn install` once, then save a file."
