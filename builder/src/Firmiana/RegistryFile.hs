{-# OPTIONS_GHC -Wall #-}
-- | Firmiana (CACHE-5): the package registry file, `registry.dat`. It is Elm's own file (Elm reads it too), so it has no
-- Firmiana stamp. Two rules of CACHE-4 apply to it:
--
-- * It is written whole (a temporary file, then a rename; Firmiana.CacheStamp.writeWhole): a build stopped inside the write
--   leaves the old file, never a short one. Before, `File.writeBytes` truncated the file and then wrote it.
-- * A file that does not decode is removed and made again from the server, with one line on stderr (not Elm's
--   "Corrupt File ... report this" box, which asks for a report of a damage that a stopped build can cause).
module Firmiana.RegistryFile
  ( read
  , write
  )
  where


import Prelude hiding (read)
import qualified Control.Exception as E
import qualified Data.ByteString.Builder as B
import qualified System.Directory as Dir
import qualified System.IO as IO

import qualified Bytes.Decode as D
import qualified File
import qualified Firmiana.CacheStamp as CacheStamp
import qualified Firmiana.JsonMode as JsonMode


-- | `Nothing` for no file, or a file that does not decode: that file is removed and the line says so (once: it is gone)
read :: D.Decoder a -> FilePath -> IO (Maybe a)
read decoder path =
  do  there <- Dir.doesFileExist path
      if not there
        then return Nothing
        else
          do  result <- D.fromFile decoder path
              case result of
                Right a -> return (Just a)
                Left _ ->
                  do  quiet <- JsonMode.enabled
                      if quiet then return () else IO.hPutStrLn IO.stderr
                        ("The package registry " ++ path ++ " is damaged: fetching it again.")
                      E.catch (Dir.removeFile path) (\e -> const (return ()) (e :: E.IOException))
                      return Nothing


write :: File.Writer t -> FilePath -> (a -> B.Builder) -> a -> IO ()
write =
  CacheStamp.writeWhole
