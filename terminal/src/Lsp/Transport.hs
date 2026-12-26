{-# LANGUAGE OverloadedStrings #-}
module Lsp.Transport
  ( Frame(..)
  , setup
  , waitInput
  , readFrame
  , writeMessage
  )
  where

-- L1 (docs/notes/LSP-D.md): the framing of the Language Server Protocol over standard input and output: header lines that end with
-- CR LF, one of them `Content-Length: N`, an empty line, N bytes. The self-hosted compiler has a hand-written twin (L5),
-- firmiana-tools/t5/kernel/Terminal/Lsp/Transport.fmn over t5_lsp.c.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.ByteString.Lazy as LBS
import qualified Control.Exception as E
import qualified Data.Char as Char
import System.IO (hFlush, hIsEOF, hSetBinaryMode, hWaitForInput, stdin, stdout)

import qualified Json.Encode as E


data Frame
  = Body BS.ByteString
  | BadFrame [Char]
  | End


setup :: IO ()
setup =
  do  hSetBinaryMode stdin True
      hSetBinaryMode stdout True


-- | L5: is there input (or its end) within so many milliseconds (negative: wait as long as it takes)? The server polls its checks
-- meanwhile; there are no threads.
waitInput :: Int -> IO Bool
waitInput ms =
  do  ready <- E.try (hWaitForInput stdin ms)
      return (either (\problem -> const True (problem :: E.IOException)) id ready)


maxBody :: Int
maxBody =
  64 * 1024 * 1024


readFrame :: IO Frame
readFrame =
  headers Nothing


-- | After a header without a usable length, the bytes of its body are read as header lines; `Content-Length:` is looked for anywhere
-- in a line, so the next message is found again, also when it follows the body without a line end.
headers :: Maybe [Char] -> IO Frame
headers found =
  do  atEnd <- hIsEOF stdin
      if atEnd
        then return End
        else
          do  raw <- BC.hGetLine stdin
              let line = BC.map Char.toLower (BC.filter (/= '\r') raw)
              let (_, at) = BS.breakSubstring "content-length:" line
              if BS.null line
                then body found
                else headers (if BS.null at then found else Just (BC.unpack (BC.strip (BS.drop 15 at))))


body :: Maybe [Char] -> IO Frame
body found =
  case found of
    Nothing ->
      return (BadFrame "a message header without Content-Length")

    Just digits ->
      case length' digits of
        Nothing ->
          return (BadFrame ("bad Content-Length: " ++ digits))

        Just n ->
          do  bytes <- BS.hGet stdin n
              return (if BS.length bytes < n then End else Body bytes)


length' :: [Char] -> Maybe Int
length' digits =
  if null digits || length digits > 9 || not (all Char.isDigit digits)
    then Nothing
    else
      let n = read digits in
      if n > maxBody then Nothing else Just n


writeMessage :: E.Value -> IO ()
writeMessage value =
  do  let bytes = LBS.toStrict (B.toLazyByteString (E.encodeUgly value))
      BS.hPut stdout (BC.pack ("Content-Length: " ++ show (BS.length bytes) ++ "\r\n\r\n"))
      BS.hPut stdout bytes
      hFlush stdout
