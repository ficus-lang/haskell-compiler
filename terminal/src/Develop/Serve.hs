{-# LANGUAGE OverloadedStrings #-}
module Develop.Serve
  ( Request(..)
  , Response(..)
  , Body(..)
  , Failure(..)
  , serve
  , childPages
  , modifiedSeconds
  , fileSize
  , decodePath
  )
  where

-- WIN-D4b3 (docs/notes/WIN-D4B.md): the server of `reactor` in the Haskell compiler, Snap. Develop.Rules decides every answer; this module
-- only carries requests and answers, as firmiana-tools/t5/kernel/Terminal/Develop/Serve.fmn (the self-hosted compiler's twin, over
-- Kernel.Serve and t5_serve.c) does. What t5_serve.c refuses before Firmiana sees a request is refused here too: another method than GET and
-- HEAD (405), a path that is not valid UTF-8 or has NUL after decoding (400), HTTP/1.1 without Host (400).
--
-- `localhost` is 127.0.0.1 and ::1: Snap binds one address per server, so there are two servers in two threads, each with its own
-- listening socket and the same handler. The second is on the port of the first (also when the port was 0). ::1 is left out where the
-- system has no IPv6; a port in use on either address stops both.

import Control.Concurrent (ThreadId, forkIO, killThread, threadDelay)
import Control.Concurrent.MVar (newEmptyMVar, takeMVar, tryPutMVar)
import qualified Control.Exception as E
import Control.Monad (forever, void)
import Control.Monad.Trans (liftIO)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BC
import qualified Data.ByteString.UTF8 as BU
import qualified Data.CaseInsensitive as CI
import qualified Data.Time.Clock.POSIX as Time
import qualified Network.Socket as Socket
import Snap.Core (Method(GET, HEAD), Snap)
import qualified Snap.Core as Snap
import Snap.Http.Server
import qualified System.Directory as Dir
import qualified System.IO.Error as Error



-- REQUESTS AND ANSWERS


-- | The path (begins with `/`, decoded once, no query), Host, If-Modified-Since, Range.
data Request =
  Request String (Maybe String) (Maybe String) (Maybe String)


-- | Status, headers, body. The server adds Date, Content-Length and Connection.
data Response =
  Response Int [(String, String)] Body


-- | `Part path start count`
data Body
  = Bytes BS.ByteString
  | Whole FilePath
  | Part FilePath Int Int


data Failure
  = PortInUse
  | Unavailable String


-- | Does `reactor` compile each page in a child process of this program? Not the Haskell compiler.
childPages :: Bool
childPages =
  False


modifiedSeconds :: FilePath -> IO Int
modifiedSeconds path =
  do  time <- Dir.getModificationTime path
      return (floor (Time.utcTimeToPOSIXSeconds time))


fileSize :: FilePath -> IO Int
fileSize path =
  fromIntegral <$> Dir.getFileSize path



-- SERVE


-- | Listen on the address (localhost, or an IP address) and the port (0: any free one), call `ready` with the port, and answer every request
-- with `handler`. Returns only when it cannot listen.
serve :: String -> Int -> (Int -> IO ()) -> (Request -> IO Response) -> IO Failure
serve address port ready handler =
  do  first <- start (if address == "localhost" then "127.0.0.1" else address) port handler
      case first of
        Left failure ->
          return failure

        Right (thread, actual) ->
          do  second <- if address == "localhost" then start "::1" actual handler else return (Left (Unavailable "-"))
              case second of
                Left PortInUse ->
                  do  killThread thread
                      return PortInUse

                _ ->
                  do  ready actual
                      forever (threadDelay 1000000000)


-- | One Snap server in a thread of its own: its thread and port once it listens.
start :: String -> Int -> (Request -> IO Response) -> IO (Either Failure (ThreadId, Int))
start address port handler =
  do  box <- newEmptyMVar
      let hook info = do
            ports <- mapM Socket.socketPort (getStartupSockets info)
            void $ tryPutMVar box (Right (case ports of { p : _ -> fromIntegral p; [] -> port }))
          config =
            setStartupHook hook $ setBind (BC.pack address) $ setPort port $ setVerbose False $
              setAccessLog ConfigNoLog $ setErrorLog ConfigNoLog $ defaultConfig
      thread <- forkIO $
        httpServe config (site handler) `E.catch` \e ->
          void $ tryPutMVar box (Left (failureOf (e :: E.SomeException)))
      result <- takeMVar box
      return (fmap (\p -> (thread, p)) result)


failureOf :: E.SomeException -> Failure
failureOf e =
  case E.fromException e of
    Just io | Error.isAlreadyInUseError io -> PortInUse
    _ -> Unavailable (show e)



-- SITE


site :: (Request -> IO Response) -> Snap ()
site handler =
  do  rq <- Snap.getRequest
      let method = Snap.rqMethod rq
      if method /= GET && method /= HEAD
        then send (Response 405 [("Content-Type", plain), ("Allow", "GET, HEAD")] (Bytes "405 Method Not Allowed\n"))
        else if Snap.rqVersion rq == (1, 1) && Snap.getHeader "Host" rq == Nothing
        then send (Response 400 [("Content-Type", plain)] (Bytes "400 Bad Request\n"))
        else
          case decodePath (BC.takeWhile (/= '?') (Snap.rqURI rq)) of
            Nothing ->
              send (Response 400 [("Content-Type", plain)] (Bytes "400 Bad Request\n"))

            Just path ->
              do  let header name = fmap BU.toString (Snap.getHeader name rq)
                  response <- liftIO $ handler (Request path (header "Host") (header "If-Modified-Since") (header "Range"))
                  send response


-- | As t5_serve.c's own answers.
plain :: String
plain =
  "text/plain;charset=utf-8"


-- | Each %XX decoded once (`+` stays), valid UTF-8, no NUL, beginning with `/`: what t5_serve.c gives.
decodePath :: BS.ByteString -> Maybe String
decodePath raw =
  do  bytes <- percent (BS.unpack raw)
      let decoded = BS.pack bytes
      let path = BU.toString decoded
      if take 1 path == "/" && notElem '\NUL' path && BU.fromString path == decoded then Just path else Nothing
  where
    percent bs =
      case bs of
        [] -> Just []
        37 : a : b : rest -> do { x <- hex a; y <- hex b; (x * 16 + y :) <$> percent rest }
        37 : _ -> Nothing
        c : rest -> (c :) <$> percent rest
    hex c
      | c >= 48 && c <= 57 = Just (c - 48)
      | c >= 65 && c <= 70 = Just (c - 55)
      | c >= 97 && c <= 102 = Just (c - 87)
      | otherwise = Nothing


send :: Response -> Snap ()
send (Response status headers body) =
  do  Snap.modifyResponse $ Snap.setResponseStatus status (reason status)
      mapM_ (\(name, value) -> Snap.modifyResponse (Snap.setHeader (CI.mk (BC.pack name)) (BU.fromString value))) headers
      case body of
        Bytes bytes ->
          do  if status == 304 then return () else Snap.modifyResponse (Snap.setContentLength (fromIntegral (BS.length bytes)))
              Snap.writeBS bytes

        Whole path ->
          do  size <- liftIO (fileSize path)
              Snap.modifyResponse (Snap.setContentLength (fromIntegral size))
              Snap.sendFile path

        Part path from count ->
          do  Snap.modifyResponse (Snap.setContentLength (fromIntegral count))
              Snap.sendFilePartial path (fromIntegral from, fromIntegral (from + count))


reason :: Int -> BS.ByteString
reason status =
  case status of
    200 -> "OK"
    206 -> "Partial Content"
    302 -> "Found"
    304 -> "Not Modified"
    400 -> "Bad Request"
    404 -> "Not Found"
    405 -> "Method Not Allowed"
    416 -> "Range Not Satisfiable"
    421 -> "Misdirected Request"
    _ -> "Internal Server Error"
