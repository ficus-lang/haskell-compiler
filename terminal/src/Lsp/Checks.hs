module Lsp.Checks
  ( Outcome(..)
  , Running
  , start
  , poll
  , cancel
  , failed
  )
  where

-- L2b (docs/notes/L2b.md): the checks that run. Each is a child (`__lsp-check`) that is ended when it takes too long or is
-- cancelled. L5 (docs/notes/L5.md): no threads; Lsp.Server polls the running checks between messages (Lsp.Host is the system),
-- so this module is translated for the self-hosted compiler.

import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.IO as IO

import qualified File
import qualified Lsp.Host as Host
import qualified Lsp.Index as Index
import qualified Lsp.Rules as Rules


data Outcome
  = Cancelled
  -- | the problems of the files, those of the files that L4 recovered, the indexes, the milliseconds it took and, for a child
  -- that failed, how
  | Finished [Rules.FileReport] [Rules.FileReport] [Index.Index] Int (Maybe [Char])


-- | the child, when it began, its time limit in milliseconds, its output, its errors, the directory of its indexes
data Running =
  Running Host.Child Int Int FilePath FilePath FilePath


-- | `start root files seconds`: the child runs in ROOT; its standard input and output are not the protocol's
start :: FilePath -> [FilePath] -> Int -> IO Running
start root files seconds =
  do  exe <- Env.getExecutablePath
      directory <- Dir.getTemporaryDirectory
      (out, handle) <- IO.openBinaryTempFile directory "lsp-check.txt"
      IO.hClose handle
      let err = out ++ ".err"
      let indexDir = out ++ ".idx.d"
      Dir.createDirectoryIfMissing True indexDir
      began <- Host.nowMillis
      child <- E.onException (Host.spawn exe ("__lsp-check" : root : indexDir : files) root out err) (clean out err indexDir)
      return (Running child began (seconds * 1000) out err indexDir)


-- | Nothing while the child runs; when it ended, or its time is up (then it is ended), the outcome
poll :: Running -> IO (Maybe Outcome)
poll running@(Running child began limit _ _ _) =
  do  exited <- Host.poll child
      now <- Host.nowMillis
      case exited of
        Just code ->
          fmap Just (E.finally (collect running code (now - began)) (cleanUp running))

        Nothing ->
          if now - began > limit
            then
              do  Host.kill child
                  cleanUp running
                  let how = "did not finish within " ++ show (div limit 1000) ++ " s and was ended"
                  return (Just (Finished (Rules.timeoutReport how) [] [] (now - began) (Just how)))
            else return Nothing


cancel :: Running -> IO ()
cancel running@(Running child _ _ _ _ _) =
  do  Host.kill child
      cleanUp running


-- | a check that could not be started or looked at
failed :: E.SomeException -> Outcome
failed problem =
  let how = "failed: " ++ show problem in
  Finished (Rules.crashReport how "") [] [] 0 (Just how)


collect :: Running -> Int -> Int -> IO Outcome
collect (Running _ _ _ out err indexDir) code ms =
  do  -- `make --report=json` writes its report to one of the two
      first <- BS.readFile out
      second <- BS.readFile err
      let output = BS.concat [first, second]
      report <- Rules.parseReport output
      indexes <- readIndexes indexDir
      recovered <- readRecovered indexDir
      if code == 0
        then return (Finished [] [] indexes ms Nothing)
        else
          case report of
            Just reports ->
              return (Finished reports recovered indexes ms Nothing)

            Nothing ->
              let how = if code < 0 then "was ended by signal " ++ show (negate code) else "ended with exit code " ++ show code
              in return (Finished (Rules.crashReport how (BU.toString output)) recovered indexes ms (Just how))


cleanUp :: Running -> IO ()
cleanUp (Running _ _ _ out err indexDir) =
  clean out err indexDir


clean :: FilePath -> FilePath -> FilePath -> IO ()
clean out err indexDir =
  do  quietly (Dir.removeFile out)
      quietly (Dir.removeFile err)
      quietly (Dir.removeDirectoryRecursive indexDir)


quietly :: IO () -> IO ()
quietly action =
  E.catch action (\problem -> const (return ()) (problem :: E.IOException))


-- | an index that cannot be read (a killed child) is skipped
readIndexes :: FilePath -> IO [Index.Index]
readIndexes dir =
  do  names <- Dir.listDirectory dir
      found <- mapM (\name -> File.readBytes Index.decoder (dir ++ "/" ++ name)) (filter (List.isSuffixOf ".idx") (List.sort names))
      return [ index | Just index <- found ]


readRecovered :: FilePath -> IO [Rules.FileReport]
readRecovered dir =
  do  names <- Dir.listDirectory dir
      found <- mapM (\name -> Rules.parseReport =<< BS.readFile (dir ++ "/" ++ name)) (filter (List.isSuffixOf ".rec") (List.sort names))
      return (concat [ reports | Just reports <- found ])
