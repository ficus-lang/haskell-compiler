-- | DIST-1: the Template Haskell helper of Firmiana.BuildInfo (a splice must use an imported function).
-- INTEG-1: the splice depends on git's HEAD file, the ref it names (or packed-refs) and the stamp file written by
-- firmiana-tests/stamp.sh, so that a ghc run after a commit recompiles Firmiana.BuildInfo (cabal starts ghc when the stamp changes).
module Firmiana.BuildGit (fixed) where

import Control.Exception (SomeException, try)
import Control.Monad (filterM, forM_)
import Language.Haskell.TH (Exp, Q, litE, runIO, stringL)
import Language.Haskell.TH.Syntax (addDependentFile)
import System.Directory (doesFileExist)
import System.Environment (lookupEnv)
import System.Exit (ExitCode)
import System.Process (readProcessWithExitCode)


-- the variable, else the git answer (with "+dirty" if tracked files differ), else "unknown"
fixed :: String -> [String] -> Bool -> Q Exp
fixed var args dirtyMark =
  do  env <- runIO (lookupEnv var)
      text <- case env of
        Just v | not (null v) -> return v
        _ ->
          do  deps <- runIO gitFiles
              forM_ deps addDependentFile
              runIO $
                do  base <- git args
                    dirty <- if dirtyMark then git ["status", "--porcelain", "--untracked-files=no", "--", ".", ":!compiler/src/Firmiana/BuildInfo.hs"] else return ""
                    return $ case base of
                      "" -> "unknown"
                      b -> b ++ (if null dirty then "" else "+dirty")
      litE (stringL text)


-- HEAD, the ref it names, packed-refs and the stamp file, as far as they exist
gitFiles :: IO [FilePath]
gitFiles =
  do  headP <- git ["rev-parse", "--git-path", "HEAD"]
      headT <- if null headP then return "" else either (const "") id <$> (try (readFile headP) :: IO (Either SomeException String))
      refP <- case words headT of
        ["ref:", r] -> git ["rev-parse", "--git-path", r]
        _ -> return ""
      packed <- git ["rev-parse", "--git-path", "packed-refs"]
      filterM doesFileExist (filter (not . null) [headP, refP, packed, "compiler/src/Firmiana/build-stamp.txt"])


git :: [String] -> IO String
git args =
  do  r <- try (readProcessWithExitCode "git" args "") :: IO (Either SomeException (ExitCode, String, String))
      return (either (const "") (takeWhile (/= '\n') . (\(_, o, _) -> o)) r)
