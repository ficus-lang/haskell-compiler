module CcMessages
  ( run
  )
  where

-- FFI-CHECK: the C compiler, with its messages on the terminal or in a file (ShimCheck reads them there).

import qualified System.Exit as Exit
import qualified System.IO as IO
import qualified System.Process as Proc


run :: Maybe FilePath -> String -> [String] -> IO Exit.ExitCode
run messages prog args =
  case messages of
    Nothing -> start (Proc.proc prog args)
    Just file ->
      do  said <- IO.openFile file IO.WriteMode
          start ((Proc.proc prog args) { Proc.std_err = Proc.UseHandle said })
  where
    start process = Proc.withCreateProcess process (\_ _ _ p -> Proc.waitForProcess p)
