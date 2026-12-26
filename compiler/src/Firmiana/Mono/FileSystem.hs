{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Firmiana.Mono.FileSystem
  ( ioErrorSource
  , fileSystemSource
  , fileSystemFull
  , taggedSource
  , fsRuntime
  , fsRuntimeMt
  , fsJsRuntime
  , ffiBytesRuntime
  , bodyUsesFs
  , runtimeOwned
  )
  where


-- Firmiana IO-d (docs/IO-DESIGN.md IO-D7, IO-D8, IO-D11, IO-D14): the runtime owned modules `Io` (the error type, overlay/Io.fmn) and
-- `FileSystem` (overlay/FileSystem.fmn), and the `Bytes` row of FFI-D2 (runtime/fmn_ffi_bytes.h).
--
-- * Both sources are written into the overlay directories of every build (Make.writeOverlay, Make.writeJsOverlays) as `.fmn` files.
--   FileSystem's `Bytes` operations import elm/bytes and its `metadata` elm/time: the lines tagged `{-bytes-}` / `{-time-}` and the
--   blocks between `-- {bytes` and `-- bytes}` (`-- {time`, `-- time}`) are left out when elm.json does not list the package (such a
--   project could not name a `Bytes` or a `Time.Posix` anyway), so a program that only reads text needs no new dependency.
-- * The shims are runtime/fmn_fs.h (emitted after the FFI runtime by a program that reaches one, `bodyUsesFs`) and their node twins
--   runtime/fmn_fs.js (Firmiana.JsOverlay). The other programs' C and JavaScript do not change.


import qualified Data.List as List

import Firmiana.Mono.Embed (embedFiles, embedFilesMt)


ioErrorSource :: String
ioErrorSource = $(embedFiles [ "overlay/Io.fmn" ])


-- | the full text (every operation)
fileSystemFull :: String
fileSystemFull = $(embedFiles [ "overlay/FileSystem.fmn" ])


-- | the text for a project that lists elm/bytes (first) and elm/time (second)
fileSystemSource :: Bool -> Bool -> String
fileSystemSource bytes time = taggedSource bytes time fileSystemFull


-- | a source with its `{-bytes-}` / `{-time-}` lines and blocks kept as listed (IO-c: overlay/Console.fmn too)
taggedSource :: Bool -> Bool -> String -> String
taggedSource bytes time full =
  unlines (go (lines full))
  where
    keep tag = case tag of { "bytes" -> bytes; _ -> time }
    tags = [ "bytes", "time" ]
    go [] = []
    go (l : rest)
      | Just t <- blockStart l = if keep t then go rest else go (skipTo t rest)
      | any (\t -> l == "-- " ++ t ++ "}") tags = go rest
      | Just t <- lineTag l = if keep t then l : go rest else go rest
      | otherwise = l : go rest
    blockStart l = case [ t | t <- tags, l == "-- {" ++ t ] of { t : _ -> Just t; [] -> Nothing }
    lineTag l = case [ t | t <- tags, ("{-" ++ t ++ "-}") `List.isSuffixOf` l ] of { t : _ -> Just t; [] -> Nothing }
    skipTo t rest = drop 1 (dropWhile (/= ("-- " ++ t ++ "}")) rest)


fsRuntime :: String
fsRuntime = $(embedFiles [ "runtime/fmn_win_fs.h", "runtime/fmn_fs.h" ])     -- WIN-C: the first is empty but on Windows


-- | T1c-4: the same for an MT program with Concurrent's scheduler: an out of memory end waits at most 100 ms for stdout
fsRuntimeMt :: String
fsRuntimeMt = $(embedFilesMt [ "runtime/fmn_win_fs.h", "runtime/fmn_fs.h" ])


fsJsRuntime :: String
fsJsRuntime = $(embedFiles [ "runtime/fmn_fs.js" ])


-- | FFI-D2's `Bytes` row: fmn_ffi_bytes, for user shims and runtime/fmn_fs.h
ffiBytesRuntime :: String
ffiBytesRuntime = $(embedFiles [ "runtime/fmn_ffi_bytes.h" ])


symbolPrefix :: String
symbolPrefix = "fmn_fs_"


-- | the generated text declares a shim of runtime/fmn_fs.h (its prototype is in the body)
bodyUsesFs :: String -> Bool
bodyUsesFs body =
  ("extern int " ++ symbolPrefix) `List.isInfixOf` body


-- | an extern symbol of runtime/fmn_fs.h declared in the overlay's FileSystem (it has the marker): the prefix `fmn_` is allowed there
runtimeOwned :: String -> [String] -> Bool
runtimeOwned sym names =
  symbolPrefix `List.isPrefixOf` sym && "fmnFileSystemBuiltin" `elem` names
