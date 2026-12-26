{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
module Firmiana.ScriptEscape
  ( escapeScript
  )
  where


-- Firmiana (COMPAT-2, #2039): JavaScript that is put inside a `<script>` element of a page. The HTML parser ends the element at
-- `</script` wherever it stands, also in a string of the program, and `<!--` changes how it reads what follows. Both get a
-- backslash after the `<`: inside a JavaScript string or regular expression `\/` and `\!` are the characters themselves, so the
-- program's values do not change. A text without the two sequences is returned as it is (Elm's page, byte for byte).


import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BS
import qualified Data.ByteString.Lazy as BL
import Data.Char (toLower)


escapeScript :: B.Builder -> B.Builder
escapeScript javascript =
  go (BL.toStrict (B.toLazyByteString javascript))
  where
    go text =
      let (front, back) = BS.break (== '<') text
      in B.byteString front <>
         case BS.uncons back of
           Nothing -> mempty
           Just (_, rest)
             | "!--" `BS.isPrefixOf` rest || BS.map toLower (BS.take 7 rest) == "/script" -> "<\\" <> go rest
             | otherwise -> "<" <> go rest
