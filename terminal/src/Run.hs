module Run
  ( Flags(..)
  , run
  , splitArgs
  )
  where

-- DX0: `ficus run src/Main.fic [-- args]`: build a temporary executable (as `make --output=NAME`), run it, remove it, and exit
-- with the program's exit code. The messages of the build go to stderr, so that stdout is the program's alone. The arguments
-- after `--` are the program's argv. IO-b (IO-D4 item 1): the runtime itself gives a worker its argv as flags when FIC_FLAGS and
-- FIC_FLAGS_FILE are not set (runtime/fic_runner.h), so `ficus run` and a built executable agree; nothing is passed here.

import qualified Control.Exception as E
import qualified System.Directory as Dir
import qualified System.Exit as Exit
import qualified System.IO as IO
import qualified GHC.IO.Handle as Handle
import qualified System.Process as Proc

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
  do  tmp <- Dir.getTemporaryDirectory
      (exe, h) <- IO.openTempFile tmp "ficus-run"
      IO.hClose h
      maybeRoot <- R.findRoot
      let cleanup =
            do  removeQuietly exe
                case maybeRoot of
                  Just root -> removeQuietly (R.toAbsolutePath root (R.Relative (Native.cPathFor exe)))
                  Nothing -> return ()
      code <- flip E.finally cleanup $
        do  toStderr (Make.run [path] (Make.Flags debug False (Just (Make.Exe exe False)) Nothing Nothing False False cc Nothing Nothing Nothing))
            Proc.withCreateProcess ((Proc.proc exe progArgs) { Proc.delegate_ctlc = True })
              (\_ _ _ p -> Proc.waitForProcess p)
      case code of
        Exit.ExitFailure n | n < 0 -> Exit.exitWith (Exit.ExitFailure (128 - n))     -- killed by signal -n: the shell's 128+n
        _ -> Exit.exitWith code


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

