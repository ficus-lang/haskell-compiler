module Lsp.Host
  ( Child
  , spawn
  , poll
  , kill
  , nowMillis
  , waitForever
  )
  where

-- L5 (docs/notes/L5.md): what `fmn lsp` needs from the system besides files and framing: a child that runs while the server
-- answers (no threads: Lsp.Server polls it), and a clock. The self-hosted compiler has a hand-written twin,
-- firmiana-tools/t5/kernel/Terminal/Lsp/Host.fmn, over t5_pg_start, t5_pg_poll and t5_pg_kill (t5_playground.c).

import qualified Control.Concurrent as Concurrent
import qualified System.Exit as Exit
import qualified System.IO as IO
import qualified System.Process as Proc
import GHC.Clock (getMonotonicTimeNSec)

import qualified NullDevice


newtype Child =
  Child Proc.ProcessHandle


-- | `spawn exe args dir out err`: standard input from the null device, output and errors to the two files (made anew)
spawn :: FilePath -> [String] -> FilePath -> FilePath -> FilePath -> IO Child
spawn exe args dir out err =
  do  nothing <- IO.openBinaryFile NullDevice.path IO.ReadMode
      outHandle <- IO.openBinaryFile out IO.WriteMode
      errHandle <- IO.openBinaryFile err IO.WriteMode
      (_, _, _, process) <-
        Proc.createProcess (Proc.proc exe args)
          { Proc.cwd = Just dir
          , Proc.std_in = Proc.UseHandle nothing
          , Proc.std_out = Proc.UseHandle outHandle
          , Proc.std_err = Proc.UseHandle errHandle
          }
      return (Child process)


-- | Nothing while it runs, else its exit code (negative: the signal that ended it)
poll :: Child -> IO (Maybe Int)
poll (Child process) =
  do  exited <- Proc.getProcessExitCode process
      return $
        case exited of
          Nothing -> Nothing
          Just Exit.ExitSuccess -> Just 0
          Just (Exit.ExitFailure n) -> Just n


-- | ends it and waits for it
kill :: Child -> IO ()
kill (Child process) =
  do  Proc.terminateProcess process
      _ <- Proc.waitForProcess process
      return ()


nowMillis :: IO Int
nowMillis =
  fmap (\ns -> fromIntegral (ns `div` 1000000)) getMonotonicTimeNSec


-- | the tests' hook FIRMIANA_LSP_CHILD_WAIT=1: a child that waits to be killed
waitForever :: IO ()
waitForever =
  Concurrent.threadDelay (600 * 1000 * 1000)
