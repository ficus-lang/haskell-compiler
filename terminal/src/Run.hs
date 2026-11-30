module Run
  ( Flags(..)
  , run
  , splitArgs
  )
  where

-- DX0: `ficus run src/Main.fic [-- args]`: build a temporary executable (as `make --output=NAME`), run it, remove it, and exit
-- with the program's exit code. The messages of the build go to stderr, so that stdout is the program's alone. The arguments
-- after `--` are the program's argv; programs read their flags from FIC_FLAGS today (runtime/fic_ports.h), so when arguments
-- are given they are also passed there, as a JSON list of strings (for a program with `List String` flags).

import qualified Control.Exception as E
import qualified Data.Char as Char
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.IO as IO
import qualified GHC.IO.Handle as Handle
import qualified System.Process as Proc
import Numeric (showHex)

import qualified Make
import qualified Native
import qualified Root as R


data Flags =
  Flags
    { _debug :: Bool
    , _cc :: Maybe String
    }


-- | the arguments of `run` before `--` (for the command line parser) and after it (for the program)
splitArgs :: [String] -> ([String], [String])
splitArgs args =
  case break (== "--") args of
    (before, _ : after) -> (before, after)
    (before, []) -> (before, [])


run :: [String] -> FilePath -> Flags -> IO ()
run progArgs path (Flags debug cc) =
  do  flagsEnv <- Env.lookupEnv "FIC_FLAGS"
      flagsFile <- Env.lookupEnv "FIC_FLAGS_FILE"
      case (progArgs, flagsEnv, flagsFile) of
        (_ : _, Just _, _) -> refuse
        (_ : _, _, Just _) -> refuse
        _ -> return ()
      tmp <- Dir.getTemporaryDirectory
      (exe, h) <- IO.openTempFile tmp "ficus-run"
      IO.hClose h
      maybeRoot <- R.findRoot
      let cleanup =
            do  removeQuietly exe
                case maybeRoot of
                  Just root -> removeQuietly (R.toAbsolutePath root (R.Relative (Native.cPathFor exe)))
                  Nothing -> return ()
      code <- flip E.finally cleanup $
        do  toStderr (Make.run [path] (Make.Flags debug False (Just (Make.Exe exe False)) Nothing Nothing False False cc Nothing))
            env <- Env.getEnvironment
            let env' = case progArgs of
                         [] -> Nothing
                         _ -> Just (("FIC_FLAGS", jsonList progArgs) : filter ((/= "FIC_FLAGS") . fst) env)
            Proc.withCreateProcess ((Proc.proc exe progArgs) { Proc.env = env', Proc.delegate_ctlc = True })
              (\_ _ _ p -> Proc.waitForProcess p)
      case code of
        Exit.ExitFailure n | n < 0 -> Exit.exitWith (Exit.ExitFailure (128 - n))     -- killed by signal -n: the shell's 128+n
        _ -> Exit.exitWith code
  where
    refuse =
      do  IO.hPutStrLn IO.stderr "ficus run: give the program's flags either as arguments after `--` or in FIC_FLAGS / FIC_FLAGS_FILE, not both"
          Exit.exitWith (Exit.ExitFailure 1)


-- | while `work` runs, what it writes to stdout goes to stderr
toStderr :: IO a -> IO a
toStderr work =
  do  IO.hFlush IO.stdout
      saved <- Handle.hDuplicate IO.stdout
      Handle.hDuplicateTo IO.stderr IO.stdout
      work `E.finally` (IO.hFlush IO.stdout >> Handle.hDuplicateTo saved IO.stdout >> IO.hClose saved)


removeQuietly :: FilePath -> IO ()
removeQuietly file =
  do  _ <- E.try (Dir.removeFile file) :: IO (Either E.IOException ())
      return ()


jsonList :: [String] -> String
jsonList items =
  "[" ++ List.intercalate "," (map jsonString items) ++ "]"


jsonString :: String -> String
jsonString s =
  "\"" ++ concatMap esc s ++ "\""
  where
    esc c
      | c == '"' = "\\\""
      | c == '\\' = "\\\\"
      | c == '\n' = "\\n"
      | c == '\t' = "\\t"
      | c == '\r' = "\\r"
      | Char.ord c < 0x20 = "\\u" ++ pad (showHex (Char.ord c) "")
      | otherwise = [c]
    pad h = replicate (4 - length h) '0' ++ h

