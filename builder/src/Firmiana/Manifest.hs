{-# LANGUAGE OverloadedStrings #-}
module Firmiana.Manifest
  ( CFfi(..)
  , check
  , readCFfi
  , carriesC
  , keptFirmiana
  , withFirmiana
  , rawField
  )
  where

-- FFI-a2 (FFI-D8 as decided): the Firmiana settings of a project live in ONE top-level object "firmiana" of its manifest,
-- elm.json (Elm 0.19.1 and 0.19.3 ignore the key) or firmiana.json (a Firmiana-only project, same schema). Its first key:
--
--   "firmiana": { "c-ffi": { "sources": [...], "include-dirs": [...], "pkg-config": [...],
--                         "libraries": [...], "cflags": [...], "ldflags": [...] } }
--
-- Every field is optional. Other keys inside "firmiana" are left alone (later tooling adds more); an unknown key inside
-- "c-ffi" is an error, so that a misspelt field does not drop a setting silently.
--
-- Elm's Outline.encode writes only the fixed fields, so Outline.write calls keptFirmiana and withFirmiana: the "firmiana" value
-- of the file on disk is written back as its raw bytes, byte for byte, as the last field.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BSC
import qualified Data.ByteString.Builder as B
import qualified System.Directory as Dir

import qualified File
import qualified Json.Decode as JD
import qualified Json.Encode as JE
import qualified Json.String as Json
import qualified Reporting.Exit as Exit
import qualified Root as R



-- C FFI SETTINGS


data CFfi =
  CFfi
    { _sources :: [String]
    , _includeDirs :: [String]
    , _pkgConfig :: [String]
    , _libraries :: [String]
    , _cflags :: [String]
    , _ldflags :: [String]
    }


-- | the "firmiana"."c-ffi" settings of manifest bytes (Nothing when absent), or the problem in the "firmiana" object
check :: FilePath -> BS.ByteString -> IO (Either Exit.Outline (Maybe CFfi))
check fileName bytes =
  do  result <- JD.fromByteString firmianaDecoder bytes
      return $
        case result of
          Left err -> Left (Exit.OutlineBadFirmiana fileName err)
          Right m -> Right (m >>= id)


readCFfi :: R.Root -> IO (Either Exit.Outline (Maybe CFfi))
readCFfi root =
  do  bytes <- File.readUtf8 (R.elm_json root)
      check (R.manifestName root) bytes


-- | does the manifest at this path have "firmiana"."c-ffi"? (a dependency that does is refused until FFI-a3)
carriesC :: FilePath -> IO Bool
carriesC path =
  do  exists <- Dir.doesFileExist path
      if not exists then return False else
        do  bytes <- File.readUtf8 path
            result <- JD.fromByteString firmianaDecoder bytes
            return $
              case result of
                Right (Just (Just _)) -> True
                _ -> False


firmianaDecoder :: JD.Decoder Exit.FirmianaProblem (Maybe (Maybe CFfi))
firmianaDecoder =
  JD.maybeField "firmiana" (JD.maybeField "c-ffi" cffiDecoder)


cffiDecoder :: JD.Decoder Exit.FirmianaProblem CFfi
cffiDecoder =
  do  names <- JD.keys
      case filter (`notElem` known) names of
        bad : _ ->
          JD.failure (Exit.FP_UnknownCField bad)

        [] ->
          CFfi
            <$> strings "sources"
            <*> strings "include-dirs"
            <*> strings "pkg-config"
            <*> strings "libraries"
            <*> strings "cflags"
            <*> strings "ldflags"
  where
    known = ["sources", "include-dirs", "pkg-config", "libraries", "cflags", "ldflags"]
    strings key = maybe [] id <$> JD.maybeField key (JD.list (Json.toChars <$> JD.jsonString))



-- KEEP THE "firmiana" OBJECT ON A REWRITE


-- | the raw bytes of the "firmiana" value of the manifest at this path, when the file is there and has one
keptFirmiana :: FilePath -> IO (Maybe BS.ByteString)
keptFirmiana path =
  do  exists <- Dir.doesFileExist path
      if exists
        then rawField "firmiana" <$> File.readUtf8 path
        else return Nothing


-- | the encoded outline with the kept "firmiana" value as its last field
withFirmiana :: Maybe BS.ByteString -> JE.Value -> JE.Value
withFirmiana kept value =
  case (kept, value) of
    (Just raw, JE.Object fields) ->
      JE.Object (fields ++ [(Json.fromChars "firmiana", JE.String (B.byteString raw))])

    _ ->
      value


-- | the raw text of the value of top-level `key` in a JSON object (Nothing when the key is absent or the text is not
-- an object). A small scanner: strings (with escapes) and nesting are tracked, values are not checked.
rawField :: BS.ByteString -> BS.ByteString -> Maybe BS.ByteString
rawField key bs =
  do  i0 <- expect '{' (ws 0)
      members (ws i0)
  where
    n = BS.length bs
    at i = BSC.index bs i
    isSpace c = c == ' ' || c == '\t' || c == '\r' || c == '\n'

    ws i
      | i < n && isSpace (at i) = ws (i + 1)
      | otherwise = i

    expect c i
      | i < n && at i == c = Just (i + 1)
      | otherwise = Nothing

    members i
      | i >= n || at i == '}' = Nothing
      | otherwise =
          do  kEnd <- skipString i
              afterColon <- expect ':' (ws kEnd)
              let vStart = ws afterColon
              vEnd <- skipValue vStart
              if slice (i + 1) (kEnd - 1) == key
                then Just (slice vStart vEnd)
                else
                  do  let j = ws vEnd
                      next <- expect ',' j
                      members (ws next)

    slice a b = BS.take (b - a) (BS.drop a bs)

    skipString i =
      expect '"' i >>= go
      where
        go j
          | j >= n = Nothing
          | at j == '\\' = go (j + 2)
          | at j == '"' = Just (j + 1)
          | otherwise = go (j + 1)

    skipValue i
      | i >= n = Nothing
      | at i == '"' = skipString i
      | at i == '{' || at i == '[' = nest (i + 1) (1 :: Int)
      | otherwise = Just (scalar i)

    scalar i
      | i < n && not (isSpace (at i)) && at i `notElem` (",}]" :: String) = scalar (i + 1)
      | otherwise = i

    nest j d
      | j >= n = Nothing
      | at j == '"' = skipString j >>= \k -> nest k d
      | at j == '{' || at j == '[' = nest (j + 1) (d + 1)
      | at j == '}' || at j == ']' = if d == 1 then Just (j + 1) else nest (j + 1) (d - 1)
      | otherwise = nest (j + 1) d
