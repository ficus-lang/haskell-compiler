{-# LANGUAGE CPP, ForeignFunctionInterface, OverloadedStrings #-}
module Playground.Host
  ( Request(..)
  , Reply(..)
  , Kind(..)
  , Spec(..)
  , Outcome(..)
  , serve
  , limitChild
  , openBrowser
  , token
  , isSymlink
  , fileInfo
  , nowMillis
  , homeDirectory
  )
  where

-- PG-3 (docs/notes/PG-3.md): what `playground` needs from the system that the translated modules cannot say. The self-hosted compiler
-- has a twin by hand, firmiana-tools/t5/kernel/Terminal/Playground/Host.fmn over Kernel.Serve (t5_serve.c with POST) and t5_playground.c.
-- Playground.Rules decides every answer; Playground does the files and the compiles.
--
-- The server listens on 127.0.0.1 alone and answers one request at a time, except that children run while the others are answered
-- (PG-3b). Of each kind at most one runs (Kind, PG-5): a newer compile kills the compile that runs (its request is answered
-- Cancelled) before it writes the build folder; a package change is refused while a compile or a change runs, and a compile while a
-- change runs; fetching the package list is refused only while it is being fetched. GET and HEAD, and POST with a body of at most
-- 8 MB (else 413); another method is 405.

import qualified Control.Concurrent as Concurrent
import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import qualified Control.Exception as E
import Control.Monad (forever, when)
import Control.Monad.Trans (liftIO)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import qualified Crypto.Random as Random
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BC
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.CaseInsensitive as CI
import qualified Data.Time.Clock.POSIX as Time
import qualified Network.Socket as Socket
import Snap.Core (Method(GET, HEAD, POST), Snap)
import qualified Snap.Core as Snap
import Snap.Http.Server
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.Info as Info
import qualified System.IO as IO
import qualified System.IO.Error as Error
import qualified System.Process as Proc
#if !defined(mingw32_HOST_OS)
import qualified System.Process.Internals as ProcI
import System.Posix.Types (CPid(..))
import Foreign.C.Types (CInt(..))
import Foreign.Marshal.Alloc (allocaBytes, mallocBytes)
import Foreign.Marshal.Utils (fillBytes)
import Foreign.Ptr (Ptr)
import Foreign.Storable (pokeByteOff)
import Data.Word (Word64)
#endif

import qualified Develop.Serve as Serve



-- REQUESTS


-- | Method (GET, HEAD or POST), path (begins with `/`, decoded once, no query), Host, Origin, Authorization, body.
data Request =
  Request String String (Maybe String) (Maybe String) (Maybe String) BS.ByteString


-- | What the handler makes of a request: an answer now, or a child. Child: its kind, the answer when it may not run now, the IO that
-- prepares it (after a compile that ran was killed; Left: an answer instead), and the function that answers when it ended, with the
-- milliseconds it took.
data Reply
  = Now Serve.Response
  | Child Kind Serve.Response (IO (Either Serve.Response Spec)) (Int -> Outcome -> IO Serve.Response)


data Kind
  = Compiling
  | Changing
  | Fetching
  deriving (Eq)


-- | The program, its arguments, its folder, the files of its output and errors, and the time limit in milliseconds.
data Spec =
  Spec FilePath [String] FilePath FilePath FilePath Int


bodyMost :: Int
bodyMost =
  8 * 1024 * 1024



-- SERVE


-- | Listen on 127.0.0.1 and the port (0: a free one), call `ready` with the port, answer every request (the handler gets the port and
-- whether a package change runs), one at a time, while children may run. Returns only when it cannot listen.
serve :: Int -> (Int -> IO ()) -> (Int -> Bool -> Request -> IO Reply) -> IO Serve.Failure
serve port ready handler =
  do  lock <- newMVar ()
      jobs <- newIORef (0, [])
      known <- Concurrent.newEmptyMVar
      box <- Concurrent.newEmptyMVar
      let hook info = do
            ports <- mapM Socket.socketPort (getStartupSockets info)
            _ <- Concurrent.tryPutMVar box (Right (case ports of { p : _ -> fromIntegral p; [] -> port }))
            return ()
          config =
            setStartupHook hook $ setBind "127.0.0.1" $ setPort port $ setVerbose False $
              setAccessLog ConfigNoLog $ setErrorLog ConfigNoLog $ defaultConfig
      _ <- Concurrent.forkIO $
        httpServe config (site (\rq -> do { actual <- Concurrent.readMVar known; one lock jobs (handler actual) rq })) `E.catch` \e ->
          do  _ <- Concurrent.tryPutMVar box (Left (failureOf (e :: E.SomeException)))
              return ()
      result <- Concurrent.takeMVar box
      case result of
        Left failure ->
          return failure

        Right actual ->
          do  Concurrent.putMVar known actual
              ready actual
              forever (Concurrent.threadDelay 1000000000) `E.finally` withMVar lock (\_ -> stopAll jobs)


-- | The number of the last child, and the children that run (number, kind, process).
type Jobs = IORef (Int, [(Int, Kind, Proc.ProcessHandle)])


running :: Jobs -> Kind -> IO Bool
running jobs kind =
  do  (_, current) <- readIORef jobs
      return (any (\(_, k, _) -> k == kind) current)


blocked :: Jobs -> Kind -> IO Bool
blocked jobs kind =
  do  compiling <- running jobs Compiling
      changing <- running jobs Changing
      fetching <- running jobs Fetching
      return $ case kind of
        Compiling -> changing
        Changing -> compiling || changing
        Fetching -> fetching


-- | A request under the lock; a child is waited for outside it, and its answer is made under it again: when a newer compile took
-- its place meanwhile, the answer is Cancelled.
one :: MVar () -> Jobs -> (Bool -> Request -> IO Reply) -> Request -> IO Serve.Response
one lock jobs handler rq =
  do  step <- withMVar lock $ \_ ->
        do  changing <- running jobs Changing
            reply <- handler changing rq
            case reply of
              Now response ->
                return (Left response)

              Child kind busy prepare finish ->
                do  refuse <- blocked jobs kind
                    if refuse
                      then return (Left busy)
                      else
                        do  stop jobs kind
                            prepared <- prepare
                            case prepared of
                              Left response ->
                                return (Left response)

                              Right spec ->
                                do  began <- nowMillis
                                    process <- start spec
                                    (n, current) <- readIORef jobs
                                    writeIORef jobs (n + 1, (n + 1, kind, process) : current)
                                    return (Right (n + 1, process, spec, began, finish))
      case step of
        Left response ->
          return response

        Right (n, process, Spec _ _ _ _ _ ms, began, finish) ->
          do  outcome <- waitLimited process ms `E.onException` withMVar lock (\_ -> stopAll jobs)
              ended <- nowMillis
              withMVar lock $ \_ ->
                do  (last_, current) <- readIORef jobs
                    if any (\(m, _, _) -> m == n) current
                      then
                        do  writeIORef jobs (last_, filter (\(m, _, _) -> m /= n) current)
                            finish (ended - began) outcome
                      else
                        finish (ended - began) Cancelled


-- | Kills the child of this kind that runs, and waits for it.
stop :: Jobs -> Kind -> IO ()
stop jobs kind =
  do  (n, current) <- readIORef jobs
      writeIORef jobs (n, filter (\(_, k, _) -> k /= kind) current)
      mapM_ (\(_, k, process) -> if k == kind then end process else return ()) current
  where
    end process =
      do  kill process
          _ <- Proc.waitForProcess process
          return ()


stopAll :: Jobs -> IO ()
stopAll jobs =
  mapM_ (stop jobs) [ Compiling, Changing, Fetching ]


failureOf :: E.SomeException -> Serve.Failure
failureOf e =
  case E.fromException e of
    Just io | Error.isAlreadyInUseError io -> Serve.PortInUse
    _ -> Serve.Unavailable (show e)


site :: (Request -> IO Serve.Response) -> Snap ()
site handler =
  do  rq <- Snap.getRequest
      let method = Snap.rqMethod rq
      let header name = fmap BU.toString (Snap.getHeader name rq)
      if method /= GET && method /= HEAD && method /= POST
        then send (Serve.Response 405 [("Content-Type", plain), ("Allow", "GET, HEAD, POST")] (Serve.Bytes "405 Method Not Allowed\n"))
        else if Snap.rqVersion rq == (1, 1) && Snap.getHeader "Host" rq == Nothing
        then send (Serve.Response 400 [("Content-Type", plain)] (Serve.Bytes "400 Bad Request\n"))
        else if method == POST && fmap (> fromIntegral bodyMost) (Snap.rqContentLength rq) == Just True
        then send (Serve.Response 413 [("Content-Type", plain)] (Serve.Bytes "413 Content Too Large\n"))
        else
          case Serve.decodePath (BC.takeWhile (/= '?') (Snap.rqURI rq)) of
            Nothing ->
              send (Serve.Response 400 [("Content-Type", plain)] (Serve.Bytes "400 Bad Request\n"))

            Just path ->
              do  Snap.extendTimeout 600     -- PG-5: a package download may take longer than Snap's 60 s
                  body <- if method == POST then Snap.readRequestBody (fromIntegral bodyMost) else return LBS.empty
                  let name = if method == POST then "POST" else if method == HEAD then "HEAD" else "GET"
                  response <- liftIO $ handler $
                    Request name path (header "Host") (header "Origin") (header "Authorization") (LBS.toStrict body)
                  send response


plain :: String
plain =
  "text/plain;charset=utf-8"


send :: Serve.Response -> Snap ()
send (Serve.Response status headers body) =
  do  Snap.modifyResponse $ Snap.setResponseStatus status (reason status)
      mapM_ (\(name, value) -> Snap.modifyResponse (Snap.setHeader (CI.mk (BC.pack name)) (BU.fromString value))) headers
      case body of
        Serve.Bytes bytes ->
          do  Snap.modifyResponse (Snap.setContentLength (fromIntegral (BS.length bytes)))
              Snap.writeBS bytes

        Serve.Whole path ->
          do  size <- liftIO (Serve.fileSize path)
              Snap.modifyResponse (Snap.setContentLength (fromIntegral size))
              Snap.sendFile path

        Serve.Part path from count ->
          do  Snap.modifyResponse (Snap.setContentLength (fromIntegral count))
              Snap.sendFilePartial path (fromIntegral from, fromIntegral (from + count))


reason :: Int -> BS.ByteString
reason status =
  case status of
    200 -> "OK"
    400 -> "Bad Request"
    403 -> "Forbidden"
    404 -> "Not Found"
    405 -> "Method Not Allowed"
    409 -> "Conflict"
    413 -> "Content Too Large"
    421 -> "Misdirected Request"
    _ -> "Internal Server Error"



-- THE COMPILING CHILD


-- | How a child ended: its exit code, killed at the time limit, or killed for a newer compile.
data Outcome
  = Exited Int
  | TimedOut
  | Cancelled


-- | The program in the folder, its output and errors into the two files.
start :: Spec -> IO Proc.ProcessHandle
start (Spec exe args cwd outFile errFile _) =
  IO.withBinaryFile outFile IO.WriteMode $ \out ->
  IO.withBinaryFile errFile IO.WriteMode $ \err ->
    do  (_, _, _, process) <- Proc.createProcess (Proc.proc exe args)
              { Proc.cwd = Just cwd, Proc.std_in = Proc.NoStream, Proc.std_out = Proc.UseHandle out, Proc.std_err = Proc.UseHandle err }
        return process


-- | Waits for the child, and kills it after `ms` milliseconds. Another thread may kill it first (stop).
waitLimited :: Proc.ProcessHandle -> Int -> IO Outcome
waitLimited process ms =
  do  begin <- nowMillis
      let loop =
            do  code <- Proc.getProcessExitCode process
                case code of
                  Just Exit.ExitSuccess -> return (Exited 0)
                  Just (Exit.ExitFailure n) -> return (Exited n)
                  Nothing ->
                    do  now <- nowMillis
                        if now - begin >= ms
                          then
                            do  kill process
                                _ <- Proc.waitForProcess process
                                return TimedOut
                          else
                            do  Concurrent.threadDelay 20000
                                loop
      loop


kill :: Proc.ProcessHandle -> IO ()
kill process =
#if !defined(mingw32_HOST_OS)
  -- under the handle's lock: a child that was waited for already (its number free again) is not signalled
  ProcI.withProcessHandle process $ \handle ->
    case handle of
      ProcI.OpenHandle pid -> c_kill pid 9 >> return ()
      _ -> return ()
#else
  Proc.terminateProcess process
#endif


-- | In the child, before it compiles: at most `mb` megabytes of data (RLIMIT_DATA: what malloc and GHC's heap take). The tests make it
-- wait (FIRMIANA_PLAYGROUND_CHILD_WAIT=1, to be killed) or use up its memory (=alloc).
limitChild :: Int -> IO ()
limitChild mb =
  do
#if !defined(mingw32_HOST_OS)
      let bytes = fromIntegral mb * 1024 * 1024 :: Word64
      _ <- allocaBytes 16 $ \p ->
        do  pokeByteOff p 0 bytes
            pokeByteOff p 8 bytes
            c_setrlimit 2 p
      return ()
#else
      return ()
#endif
#if !defined(mingw32_HOST_OS)
      -- PG-3b: the child goes when the playground goes (its parent changes)
      parent <- c_getppid
      _ <- Concurrent.forkIO $ forever $
        do  Concurrent.threadDelay 300000
            now <- c_getppid
            when (now /= parent) (c_exit 9)
#endif
      hook <- Env.lookupEnv "FIRMIANA_PLAYGROUND_CHILD_WAIT"
      when (hook == Just "1") $ forever (Concurrent.threadDelay 1000000)
      when (hook == Just "alloc") $ forever eat


eat :: IO ()
eat =
#if !defined(mingw32_HOST_OS)
  do  p <- mallocBytes (64 * 1024 * 1024)
      fillBytes p 1 (64 * 1024 * 1024)
#else
  return ()
#endif


#if !defined(mingw32_HOST_OS)
foreign import ccall unsafe "kill" c_kill :: ProcI.PHANDLE -> CInt -> IO CInt
foreign import ccall unsafe "getppid" c_getppid :: IO CInt
foreign import ccall unsafe "_exit" c_exit :: CInt -> IO ()
foreign import ccall unsafe "setrlimit" c_setrlimit :: CInt -> Ptr () -> IO CInt
#endif



-- SMALL THINGS


-- | Opens the URL in the browser of the desktop and does not wait for it. False when there is nothing to open it with.
openBrowser :: String -> IO Bool
openBrowser url =
  do  let opener = if Info.os == "darwin" then "open" else "xdg-open"
      found <- Dir.findExecutable opener
      case found of
        Nothing ->
          return False

        Just exe ->
          do  result <- E.try $ Proc.createProcess (Proc.proc exe [url])
                { Proc.std_in = Proc.NoStream, Proc.std_out = Proc.NoStream, Proc.std_err = Proc.NoStream, Proc.new_session = True }
              case result of
                Left e -> const (return False) (e :: E.SomeException)
                Right _ -> return True


-- | 16 random bytes as 32 hex digits.
token :: IO String
token =
  do  bytes <- Random.getRandomBytes 16
      return (concatMap (\b -> [ digit (div b 16), digit (mod b 16) ]) (BS.unpack (bytes :: BS.ByteString)))
  where
    digit n = "0123456789abcdef" !! fromIntegral n


isSymlink :: FilePath -> IO Bool
isSymlink path =
  do  result <- E.try (Dir.pathIsSymbolicLink path)
      case result of
        Left e -> const (return False) (e :: E.IOException)
        Right b -> return b


-- | Size in bytes and modification time in nanoseconds of a regular file, or Nothing.
fileInfo :: FilePath -> IO (Maybe (Int, Int))
fileInfo path =
  do  exists <- Dir.doesFileExist path
      if not exists
        then return Nothing
        else
          do  result <- E.try $
                do  size <- Dir.getFileSize path
                    time <- Dir.getModificationTime path
                    return (fromIntegral size, floor (Time.utcTimeToPOSIXSeconds time * 1000000000))
              case result of
                Left e -> const (return Nothing) (e :: E.IOException)
                Right info -> return (Just info)


nowMillis :: IO Int
nowMillis =
  do  t <- Time.getPOSIXTime
      return (floor (t * 1000))


homeDirectory :: IO FilePath
homeDirectory =
  Dir.getHomeDirectory
