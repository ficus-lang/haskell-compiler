module Lsp.Checks
  ( Outcome(..)
  , Running(..)
  , start
  , cancel
  )
  where

-- L2b (docs/notes/L2b.md): the checks that run. Each is a thread that runs the child (`__lsp-check`), ends it when it takes too long
-- or is cancelled, and hands the outcome to the server's loop. A check that replaces one waits until that one's child is gone.

import qualified Control.Concurrent as Concurrent
import Control.Concurrent.MVar (MVar, newEmptyMVar, putMVar, readMVar)
import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.List as List
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import GHC.Clock (getMonotonicTime)
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.IO as IO
import qualified System.Process as Proc

import qualified File
import qualified Lsp.Index as Index
import qualified Lsp.Rules as Rules
import qualified NullDevice


data Outcome
  = Cancelled
  -- | the problems of the files, those of the files that L4 recovered, the indexes, the milliseconds it took and, for a child
  -- that failed, how
  | Finished [Rules.FileReport] [Rules.FileReport] [Index.Index] Int (Maybe [Char])


data Running =
  Running
    { _cancelled :: IORef Bool
    , _done :: MVar ()                  -- filled when the child is gone and the outcome was handed over
    }


cancel :: Running -> IO ()
cancel (Running cancelled _) =
  writeIORef cancelled True


-- | `start previous root files seconds deliver`
start :: Maybe Running -> FilePath -> [FilePath] -> Int -> (Outcome -> IO ()) -> IO Running
start previous root files seconds deliver =
  do  cancelled <- newIORef False
      done <- newEmptyMVar
      let body =
            do  maybe (return ()) (readMVar . _done) previous
                result <- E.try (runChild cancelled root files seconds)
                deliver $
                  case result of
                    Right outcome -> outcome
                    Left problem ->
                      let how = "failed: " ++ show (problem :: E.SomeException)
                      in Finished (Rules.crashReport how "") [] [] 0 (Just how)
      _ <- Concurrent.forkIO (E.finally body (putMVar done ()))
      return (Running cancelled done)


data End
  = Exited Exit.ExitCode
  | TimedOut
  | Stopped


-- | polls, so that a cancel or the timeout can end the child
await :: IORef Bool -> Double -> Proc.ProcessHandle -> IO End
await cancelled deadline process =
  do  exited <- Proc.getProcessExitCode process
      case exited of
        Just code ->
          return (Exited code)

        Nothing ->
          do  stop <- readIORef cancelled
              now <- getMonotonicTime
              if stop || now > deadline
                then
                  do  Proc.terminateProcess process
                      _ <- Proc.waitForProcess process
                      return (if stop then Stopped else TimedOut)
                else
                  do  Concurrent.threadDelay 10000
                      await cancelled deadline process


runChild :: IORef Bool -> FilePath -> [FilePath] -> Int -> IO Outcome
runChild cancelled root files seconds =
  do  skip <- readIORef cancelled
      if skip
        then return Cancelled
        else
          do  exe <- Env.getExecutablePath
              directory <- Dir.getTemporaryDirectory
              (out, outHandle) <- IO.openBinaryTempFile directory "lsp-check.txt"
              let indexDir = out ++ ".idx.d"
              E.finally
                (do  -- the child's standard input and output are not the protocol's
                     Dir.createDirectoryIfMissing True indexDir
                     nothing <- IO.openBinaryFile NullDevice.path IO.ReadMode
                     let process = (Proc.proc exe ("__lsp-check" : root : indexDir : files))
                                     { Proc.std_in = Proc.UseHandle nothing
                                     , Proc.std_out = Proc.UseHandle outHandle
                                     , Proc.std_err = Proc.UseHandle outHandle
                                     }
                     begin <- getMonotonicTime
                     end <- Proc.withCreateProcess process $ \_ _ _ handle_ ->
                              await cancelled (begin + fromIntegral seconds) handle_
                     now <- getMonotonicTime
                     let ms = round ((now - begin) * 1000)
                     case end of
                       Stopped ->
                         return Cancelled

                       TimedOut ->
                         do  let how = "did not finish within " ++ show seconds ++ " s and was ended"
                             return (Finished (Rules.timeoutReport how) [] [] ms (Just how))

                       Exited code ->
                         do  output <- BS.readFile out
                             report <- Rules.parseReport output
                             indexes <- readIndexes indexDir
                             recovered <- readRecovered indexDir
                             case (code, report) of
                               (Exit.ExitSuccess, _) ->
                                 return (Finished [] [] indexes ms Nothing)

                               (_, Just reports) ->
                                 return (Finished reports recovered indexes ms Nothing)

                               (Exit.ExitFailure n, Nothing) ->
                                 let how = if n < 0 then "was ended by signal " ++ show (negate n) else "ended with exit code " ++ show n
                                 in return (Finished (Rules.crashReport how (BU.toString output)) recovered indexes ms (Just how)))
                (do  IO.hClose outHandle
                     Dir.removeFile out
                     Dir.removeDirectoryRecursive indexDir)


-- | an index that cannot be read (a killed child) is skipped
readIndexes :: FilePath -> IO [Index.Index]
readIndexes dir =
  do  names <- Dir.listDirectory dir
      found <- mapM (\name -> File.readBytes Index.decoder (dir ++ "/" ++ name)) (filter (List.isSuffixOf ".idx") names)
      return [ index | Just index <- found ]


readRecovered :: FilePath -> IO [Rules.FileReport]
readRecovered dir =
  do  names <- Dir.listDirectory dir
      found <- mapM (\name -> Rules.parseReport =<< BS.readFile (dir ++ "/" ++ name)) (filter (List.isSuffixOf ".rec") names)
      return (concat [ reports | Just reports <- found ])
