-- | PUB-0 (docs/notes/WIN-D4P.md, P1): git for `publish`, which only reads the exit code. Elm 0.19.3 made pipes for git's output
-- and never read them: a tag whose commit names more than about 64 KB of files filled one, and both processes waited for ever.
module PublishGit
  ( run
  )
  where


import qualified System.Exit as Exit
import qualified System.Info as Info
import qualified System.IO as IO
import qualified System.Process as Process


run :: FilePath -> [String] -> IO Exit.ExitCode
run git args =
  -- a handle for each stream: createProcess closes the ones it is given
  do  input <- open IO.ReadMode
      output <- open IO.WriteMode
      errors <- open IO.WriteMode
      let process =
            (Process.proc git args)
              { Process.std_in  = Process.UseHandle input
              , Process.std_out = Process.UseHandle output
              , Process.std_err = Process.UseHandle errors
              }
      Process.withCreateProcess process $ \_ _ _ handle ->
        Process.waitForProcess handle


open :: IO.IOMode -> IO IO.Handle
open =
  IO.openBinaryFile (if Info.os == "mingw32" then "NUL" else "/dev/null")
