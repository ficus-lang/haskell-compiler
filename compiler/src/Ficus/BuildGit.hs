-- | DIST-1: the Template Haskell helper of Ficus.BuildInfo (a splice must use an imported function).
module Ficus.BuildGit (fixed) where

import Control.Exception (SomeException, try)
import Language.Haskell.TH (Exp, Q, litE, runIO, stringL)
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
          runIO $
            do  base <- git args
                dirty <- if dirtyMark then git ["status", "--porcelain", "--untracked-files=no", "--", ".", ":!compiler/src/Ficus/BuildInfo.hs"] else return ""
                return $ case base of
                  "" -> "unknown"
                  b -> b ++ (if null dirty then "" else "+dirty")
      litE (stringL text)


git :: [String] -> IO String
git args =
  do  r <- try (readProcessWithExitCode "git" args "") :: IO (Either SomeException (ExitCode, String, String))
      return (either (const "") (takeWhile (/= '\n') . (\(_, o, _) -> o)) r)
