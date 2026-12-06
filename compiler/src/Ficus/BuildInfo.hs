{-# LANGUAGE TemplateHaskell #-}
-- | DIST-1: the git commit and date of the source, fixed when this module is compiled (touch the file to refresh them).
-- FICUS_BUILD_COMMIT and FICUS_BUILD_DATE override git (a tarball built outside a checkout).
module Ficus.BuildInfo (buildCommit, buildDate) where

import Control.Exception (SomeException, try)
import Language.Haskell.TH (Exp, Q, litE, runIO, stringL)
import System.Environment (lookupEnv)
import System.Process (readProcessWithExitCode)


buildCommit :: String
buildCommit =
  $(fixed "FICUS_BUILD_COMMIT" ["rev-parse", "--short=8", "HEAD"] True)


buildDate :: String
buildDate =
  $(fixed "FICUS_BUILD_DATE" ["log", "-1", "--format=%cs"] False)


-- the variable, else the git answer (with "+dirty" if tracked files differ), else "unknown"
fixed :: String -> [String] -> Bool -> Q Exp
fixed var args dirtyMark =
  do  env <- runIO (lookupEnv var)
      text <- case env of
        Just v | not (null v) -> return v
        _ ->
          runIO $
            do  base <- git args
                dirty <- if dirtyMark then git ["status", "--porcelain", "--untracked-files=no"] else return ""
                return $ case base of
                  "" -> "unknown"
                  b -> b ++ (if null dirty then "" else "+dirty")
      litE (stringL text)


git :: [String] -> IO String
git args =
  do  r <- try (readProcessWithExitCode "git" args "") :: IO (Either SomeException (a0, String, String))
      return (either (const "") (takeWhile (/= '\n') . (\(_, o, _) -> o)) r)
