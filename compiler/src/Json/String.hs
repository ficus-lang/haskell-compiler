{-# OPTIONS_GHC -Wall -fno-warn-name-shadowing #-}
{-# LANGUAGE BangPatterns, EmptyDataDecls, TemplateHaskell #-}
module Json.String
  ( String
  , isEmpty
  --
  , fromAddr
  , fromStringUnsafe
  , fromChars
  , fromSnippet
  , fromComment
  --
  , toChars
  , toBuilder
  )
  where


import Prelude hiding (String)
import qualified Data.ByteString.Builder as B
import qualified Data.Utf8 as Utf8
import Data.Utf8 (MBA, newByteArray, copyFromPos, freeze, writeWord8)
import GHC.IO (stToIO)
import Control.Monad.ST (RealWorld, ST)
import GHC.Word (Word8)
import System.IO.Unsafe (unsafePerformIO)

import qualified Crash
import qualified String as S

import qualified Parse.Primitives as P



-- JSON STRINGS


-- INVARIANT: any Json.String is appropriately escaped already
-- PERF: is this the right representation for Json.String? Maybe ByteString instead?
--
type String =
  Utf8.Utf8 JSON_STRING


data JSON_STRING


isEmpty :: String -> Bool
isEmpty =
  Utf8.isEmpty



-- FROM


fromAddr :: P.Pos -> P.Pos -> IO String
fromAddr =
  Utf8.fromAddr


fromChars :: [Char] -> String
fromChars =
  Utf8.fromChars


fromSnippet :: P.Snippet -> IO String
fromSnippet =
  Utf8.fromSnippet


fromStringUnsafe :: S.String -> String
fromStringUnsafe =
  Utf8.fromString



-- TO


toChars :: String -> [Char]
toChars =
  Utf8.toChars


{-# INLINE toBuilder #-}
toBuilder :: String -> B.Builder
toBuilder =
  Utf8.toBuilder



-- FROM COMMENT


fromComment :: P.Snippet -> String
fromComment (P.Snippet fpc pos end _) =
  unsafePerformIO $
    fromChunks fpc (chompChunks pos end pos [])


chompChunks :: P.Pos -> P.Pos -> P.Pos -> [Chunk] -> [Chunk]
chompChunks pos end start revChunks =
  if P.notLtAddr pos end then
    reverse (addSlice start end revChunks)
  else
    case P.byteAt pos 0 of
      0x0A {-\n-} -> chompEscape 0x6E {-n-} pos end start revChunks
      0x22 {-"-}  -> chompEscape 0x22 {-"-} pos end start revChunks
      0x5C {-\-}  -> chompEscape 0x5C {-\-} pos end start revChunks
      0x0D {-\r-} ->
        let
          !newPos = P.plus pos 1
        in
        chompChunks newPos end newPos (addSlice start pos revChunks)

      word ->
        let
          !width = getCharWidth word
          !newPos = P.plus pos width
        in
        chompChunks newPos end start revChunks


chompEscape :: Word8 -> P.Pos -> P.Pos -> P.Pos -> [Chunk] -> [Chunk]
chompEscape escape pos end start revChunks =
  let
    !pos1 = P.plus pos 1
  in
  chompChunks pos1 end pos1 (Escape escape : addSlice start pos revChunks)


addSlice :: P.Pos -> P.Pos -> [Chunk] -> [Chunk]
addSlice start end revChunks =
  if P.eqAddr start end
    then revChunks
    else Slice start (P.minus end start) : revChunks


getCharWidth :: Word8 -> Int
getCharWidth word
  | word < 0x80 = 1
  | word < 0xc0 = $(Crash.crash 'getCharWidth) "Need UTF-8 encoded input. Ran into unrecognized bits."
  | word < 0xe0 = 2
  | word < 0xf0 = 3
  | word < 0xf8 = 4
  | True        = $(Crash.crash 'getCharWidth) "Need UTF-8 encoded input. Ran into unrecognized bits."



-- FROM CHUNKS


data Chunk
  = Slice P.Pos {-# UNPACK #-} !Int
  | Escape Word8


fromChunks :: P.Anchor -> [Chunk] -> IO String
fromChunks fpc chunks =
  do  let !len = sum (map chunkToWidth chunks)
      utf8 <- stToIO (do  mba <- newByteArray len
                          writeChunks mba 0 chunks
                          freeze mba)
      P.touch fpc utf8


chunkToWidth :: Chunk -> Int
chunkToWidth chunk =
  case chunk of
    Slice _ len -> len
    Escape _    -> 2


writeChunks :: MBA RealWorld -> Int -> [Chunk] -> ST RealWorld ()
writeChunks mba off chunks =
  case chunks of
    [] ->
      return ()

    chunk : chunks ->
      case chunk of
        Slice pos len ->
          do  copyFromPos pos mba off len
              writeChunks mba (off + len) chunks

        Escape word ->
          do  writeWord8 mba (off    ) 0x5C {-\-}
              writeWord8 mba (off + 1) word
              writeChunks mba (off + 2) chunks
