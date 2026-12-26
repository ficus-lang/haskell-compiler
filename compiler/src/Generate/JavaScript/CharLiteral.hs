{-# OPTIONS_GHC -Wall #-}
-- | The text between the quotes of a JavaScript string for a `Char` literal, from the number of its code point: a lone surrogate
-- (`'\u{D800}'` in a `.elm` file) has three bytes, as Elm writes it, and no `Char` of Firmiana can hold one (T5-src2).
module Generate.JavaScript.CharLiteral
  ( toBuilder
  )
  where


import qualified Data.ByteString.Builder as B
import Data.Word (Word8)

import qualified Bytes.Encode as E


toBuilder :: Int -> B.Builder
toBuilder code =
  if code == 0x5C || code == 0x27 then escape (fromIntegral code)
  else if code >= 0x20 then E.codePoint code
  else
    case code of
      0x08 -> escape 0x62
      0x0C -> escape 0x66
      0x0A -> escape 0x6E
      0x0D -> escape 0x72
      0x09 -> escape 0x74
      _    ->
        -- \u0000 to \u001f
        escape 0x75 <> B.word8 0x30 <> B.word8 0x30
          <> (if code < 0x10 then B.word8 0x30 <> hexDigit code else B.word8 0x31 <> hexDigit (code - 0x10))


escape :: Word8 -> B.Builder
escape letter =
  B.word8 0x5C <> B.word8 letter


hexDigit :: Int -> B.Builder
hexDigit n =
  B.word8 (fromIntegral (if n < 10 then n + 0x30 else n + 0x57))
