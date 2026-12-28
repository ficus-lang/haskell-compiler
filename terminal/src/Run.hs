module Run
  ( Flags(..)
  , run
  , splitArgs
  )
  where

-- DX0: `fmn run src/Main.fmn [-- args]`: build a temporary executable (as `make --output=NAME`), run it, remove it, and exit
-- with the program's exit code. The messages of the build go to stderr, so that stdout is the program's alone. The arguments
-- after `--` are the program's argv. IO-b (IO-D4 item 1): the runtime itself gives a worker its argv as flags when FMN_FLAGS and
-- FMN_FLAGS_FILE are not set (runtime/fmn_runner.h), so `fmn run` and a built executable agree; nothing is passed here.

import qualified Control.Exception as E
import qualified System.Directory as Dir
import qualified System.IO as IO
import qualified System.Process as Proc

import qualified CheckFallback
import qualified CommandIO
import qualified Make
import qualified Native
import qualified NativeSplit
import qualified Root as R
import qualified WinHost


data Flags =
  Flags
    { _debug :: Bool
    , _optimize :: Bool     -- DEV-1: the production build (DevMode)
    , _cc :: Maybe String
    }


-- | the arguments of `run` before `--` (for the command line parser) and after it (for the program)
splitArgs :: [String] -> ([String], [String])
splitArgs args =
  case break (== "--") args of
    (before, _ : after) -> (before, after)
    (before, []) -> (before, [])


run :: [String] -> FilePath -> Flags -> IO ()
run progArgs path (Flags debug optimize cc) =
  do  tmp <- Dir.getTemporaryDirectory
      (exe, h) <- IO.openTempFile tmp (WinHost.withExe "firmiana-run")     -- WIN-D3: Windows starts NAME.exe only
      IO.hClose h
      maybeRoot <- R.findRoot
      let cleanup =
            do  removeQuietly exe
                case maybeRoot of
                  Just root ->
                    do  let cFile = R.toAbsolutePath root (R.Relative (Native.cPathFor exe))
                        removeQuietly cFile
                        _ <- E.try (Dir.removeDirectoryRecursive (NativeSplit.partsDir cFile)) :: IO (Either E.IOException ())     -- CS-2
                        return ()
                  Nothing -> return ()
      result <- flip E.finally cleanup $
        do  refused <- CommandIO.toStderr (Make.runOnce [path] (Make.Flags debug optimize (Just (Make.Exe exe False)) Nothing Nothing False False cc Nothing Nothing Nothing False False False False))
            case refused of
              Just again -> return (Left again)
              Nothing ->
                do  CheckFallback.leave
                    Right <$> Proc.withCreateProcess ((Proc.proc exe progArgs) { Proc.delegate_ctlc = True })
                                (\_ _ _ p -> Proc.waitForProcess p)
      case result of
        Left again -> Make.restart again     -- CHECK-FALLBACK: the whole command, here where stdout is the program's
        Right code -> CommandIO.exitAsProgram code


removeQuietly :: FilePath -> IO ()
removeQuietly file =
  do  _ <- E.try (Dir.removeFile file) :: IO (Either E.IOException ())
      return ()

