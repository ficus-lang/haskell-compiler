{-# OPTIONS_GHC -Wall #-}
-- | LONG-NAMES: the name of a module's file below elm-stuff (.elmi, .elmo, .types), which is the module name with `-` for
-- `.` and the extension. A file system takes no name of more than 255 bytes, and a module name has no limit (its parts are
-- folders). A longer name is the start of the module name, `~` and the SHA-256 of the whole name: `~` is in no module
-- name, so it is never the file of another module. The start is 40 characters, at most 160 bytes of UTF-8.
module Firmiana.CacheName
  ( file
  )
  where


import qualified Data.ByteString.Builder as B
import qualified Data.Digest.Pure.SHA as SHA
import System.FilePath ((<.>))

import qualified AST.Prim.Module as Module


file :: Module.Name -> String -> FilePath
file name ext =
  if Module.size name + 1 + length ext <= 255
    then Module.toDashPath name <.> ext
    else
      take 40 (Module.toDashPath name) ++ "~" ++ SHA.showDigest (SHA.sha256 (B.toLazyByteString (Module.toBuilder name)))
        <.> ext
