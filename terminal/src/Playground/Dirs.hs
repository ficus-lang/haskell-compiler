{-# LANGUAGE OverloadedStrings #-}
module Playground.Dirs
  ( SourceDir(..)
  , sourceDirs
  , inside
  , path
  , buildOutline
  )
  where

-- PG-3b (docs/notes/PG-3.md): the source directories of the playground's project, from its elm.json, in both compilers (translated
-- by t5). A module's path in the API stays below its source directory (`Data/Stack.elm`); Playground finds the directory that has
-- it, and a new module goes to the first one.
--
-- A directory inside the folder (a relative path whose parts are no `..` and begin with no `.`) is listed, written and compiled. One
-- outside it (absolute, or with `..`) is compiled only: the page neither lists nor writes it, so that the playground writes nowhere
-- but below the folder. An elm.json that cannot be read, or that of a package, has `src` alone.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Lazy as LBS
import qualified Data.List as List
import qualified Data.Char as Char
import qualified Data.NonEmptyList as NE
import System.FilePath ((</>))
import qualified System.FilePath as FP

import qualified Elm.Outline as Outline
import qualified Firmiana.Manifest as Manifest
import qualified Json.Decode as D
import qualified Json.Encode as E
import qualified Json.String as Json
import qualified Root as R



-- SOURCE DIRECTORIES


data SourceDir
  = Inside [String]     -- its parts below the folder; [] is the folder itself
  | Outside FilePath    -- as elm.json says it


-- | The source directories of the elm.json text, in order, each once.
sourceDirs :: BS.ByteString -> IO [SourceDir]
sourceDirs bytes =
  do  result <- D.fromByteString (D.field "source-directories" (D.list D.jsonString)) bytes
      case result of
        Right names@(_ : _) -> return (List.nubBy same (map (classify . Json.toChars) names))
        _ -> return [ Inside [ "src" ] ]


classify :: String -> SourceDir
classify name =
  let parts = filter (/= ".") (FP.splitDirectories name) in
  if not (FP.isRelative name) || any (\p -> take 1 p == "." || any Char.isControl p) parts || List.isInfixOf ":" name
    then Outside name
    else Inside parts


same :: SourceDir -> SourceDir -> Bool
same a b =
  case (a, b) of
    (Inside x, Inside y) -> x == y
    (Outside x, Outside y) -> x == y
    _ -> False


-- | The parts of the directories inside the folder, in order.
inside :: [SourceDir] -> [[String]]
inside dirs =
  concatMap (\d -> case d of { Inside parts -> [parts]; Outside _ -> [] }) dirs


-- | The folder of a directory inside it.
path :: FilePath -> [String] -> FilePath
path dir parts =
  List.foldl' (</>) dir parts



-- THE BUILD FOLDER


-- | The elm.json of DIR/.playground-build, which has the directories inside the folder at the same places. Directories outside it
-- become absolute paths (`..` would lead elsewhere from one level down): then the outline is written anew, with its "firmiana" object.
-- Without such a directory, or when it cannot be decoded, the bytes stay as they are.
buildOutline :: FilePath -> [SourceDir] -> BS.ByteString -> IO BS.ByteString
buildOutline dir dirs bytes =
  if null [ () | Outside _ <- dirs ] then return bytes else
    do  result <- D.fromByteString Outline.decoder bytes
        case result of
          Right (Outline.App app) ->
            case map (toRoot dir) dirs of
              first : rest ->
                do  let outline = Outline.App (app { Outline._app_source_dirs = NE.List first rest })
                    return (LBS.toStrict (B.toLazyByteString (E.encode (Manifest.withFirmiana (Manifest.rawField "firmiana" bytes) (Outline.encode outline)))))
              [] -> return bytes
          _ -> return bytes


toRoot :: FilePath -> SourceDir -> R.Path
toRoot dir d =
  case d of
    Inside [] -> R.Relative "."
    Inside parts -> R.Relative (List.intercalate "/" parts)
    Outside name -> R.Absolute (dir </> name)

