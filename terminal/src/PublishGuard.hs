{-# LANGUAGE OverloadedStrings #-}
-- | PUB-0 (docs/notes/WIN-D4P.md): is the package of `publish` a Firmiana package? Asked before the first request to the network:
-- a Firmiana package must not go to Elm's package site, where Elm users would get a package that Elm cannot compile.
module PublishGuard
  ( check
  )
  where


import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.List as List
import qualified Data.Map as Map
import qualified System.Directory as Dir
import qualified System.FilePath as FP
import System.FilePath ((</>))

import qualified AST.Prim.Module as Module
import qualified AST.Source as Src
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Firmiana.JsOverlay as JsOverlay
import qualified File
import qualified Json.Decode as D
import qualified Json.String as Json
import qualified Parse.Module as Parse
import qualified Reporting.Annotation as A
import qualified Root as R


-- | (the file, what it has that only Firmiana has) for the first mark found: the manifest, then `src` (.fmn modules, then the
-- .elm modules in the order of their paths). Nothing for applications and for what `publish` reports itself (no manifest, a bad one).
check :: R.Root -> R.PackageCache -> IO (Maybe (FilePath, String))
check root cache =
  do  let manifest = R.elm_json root
      there <- Dir.doesFileExist manifest
      if not there then return Nothing else
        do  bytes <- File.readUtf8 manifest
            kind <- D.fromByteString (D.field "type" D.jsonString) bytes
            keys <- D.fromByteString D.keys bytes
            hasFirmianaJson <- Dir.doesFileExist (R.toAbsolutePath root (R.Relative "firmiana.json"))
            case kind :: Either (D.Error ()) Json.String of
              Right t | Json.toChars t == "package" ->
                if hasFirmianaJson then return (Just ("firmiana.json", "has a firmiana.json"))
                else if either (const False) (elem "firmiana") (keys :: Either (D.Error ()) [BS.ByteString])
                  then return (Just (R.manifestName root, "has a \"firmiana\" object in " ++ R.manifestName root))
                  else checkSources root cache

              _ ->
                return Nothing


checkSources :: R.Root -> R.PackageCache -> IO (Maybe (FilePath, String))
checkSources root cache =
  do  files <- List.sort <$> sourceFiles (R.src root)
      let relative file = "src" </> FP.makeRelative (R.src root) file
      case List.find ((== ".fmn") . FP.takeExtension) files of
        Just file ->
          return (Just (relative file, "has a .fmn module"))

        Nothing ->
          do  outline <- Outline.read root
              case outline of
                Right (Outline.Pkg (Outline.PkgOutline pkg _ _ _ _ deps _ _)) ->
                  do  provided <- exposedBy cache (Map.keys deps)
                      let own = map (moduleName . FP.makeRelative (R.src root)) files
                      -- a name of the package's own or of a dependency is not Firmiana's; with a dependency that is not in the
                      -- cache that cannot be told (the build then fails on a Firmiana import: a package without a .fmn module sees no overlay)
                      let firmianaOnly = case provided of
                            Just names -> filter (`notElem` (own ++ names)) (map JsOverlay.joModule JsOverlay.jsOverlays)
                            Nothing -> []
                      first (checkModule pkg firmianaOnly relative) [ f | f <- files, FP.takeExtension f == ".elm" ]

                _ ->
                  return Nothing


checkModule :: Pkg.Name -> [String] -> (FilePath -> FilePath) -> FilePath -> IO (Maybe (FilePath, String))
checkModule pkg firmianaOnly relative file =
  do  source <- File.readUtf8 file
      result <- Parse.fromByteString (Parse.Package pkg) source
      case result of
        Right (Src.Module _ _ _ imports _ _ _ _ _) ->
          return $
            case [ name | Src.Import (A.At _ m) _ _ <- imports, let name = Module.toChars m, name `elem` firmianaOnly ] of
              name : _ -> Just (relative file, "imports " ++ name ++ ", a module that only Firmiana has")
              [] -> Nothing

        Left _ ->
          -- `extern` is no Elm: a .elm file with such a declaration does not parse as Elm
          do  firmiana <- Parse.fromByteStringFmn True (Parse.Package pkg) source
              return $
                case firmiana of
                  Right _ | any isExtern (BS8.lines source) -> Just (relative file, "has an `extern` declaration")
                  _ -> Nothing


-- | the first line of an extern declaration (Parse.Extern): `extern`, maybe `task` and `async`, then the C symbol in quotes
isExtern :: BS.ByteString -> Bool
isExtern line =
  case BS8.words line of
    "extern" : rest ->
      BS8.isPrefixOf "\"" (BS8.unwords (dropWhile (`elem` ["task", "async"]) rest))

    _ ->
      False


sourceFiles :: FilePath -> IO [FilePath]
sourceFiles dir =
  do  there <- Dir.doesDirectoryExist dir
      if not there then return [] else
        do  names <- Dir.listDirectory dir
            fmap concat $ flip mapM names $ \name ->
              do  let path = dir </> name
                  isDir <- Dir.doesDirectoryExist path
                  if isDir
                    then sourceFiles path
                    else return [ path | FP.takeExtension name `elem` [".elm", ".fmn"] ]


moduleName :: FilePath -> String
moduleName =
  map (\c -> if FP.isPathSeparator c then '.' else c) . FP.dropExtension


-- | the modules that the direct dependencies expose (every version in the package cache); Nothing when one of them is not there
exposedBy :: R.PackageCache -> [Pkg.Name] -> IO (Maybe [String])
exposedBy cache pkgs =
  fmap (fmap concat . sequence) $ flip mapM pkgs $ \pkg ->
    do  let dir = FP.takeDirectory (R.package cache pkg V.one)
        there <- Dir.doesDirectoryExist dir
        versions <- if there then Dir.listDirectory dir else return []
        found <- flip mapM versions $ \version ->
          do  let manifest = dir </> version </> "elm.json"
              exists <- Dir.doesFileExist manifest
              if not exists then return Nothing else
                do  bytes <- File.readUtf8 manifest
                    outline <- D.fromByteString Outline.decoder bytes
                    return $
                      case outline of
                        Right (Outline.Pkg (Outline.PkgOutline _ _ _ _ exposed _ _ _)) ->
                          Just (map Module.toChars (Outline.flattenExposed exposed))
                        _ -> Nothing
        return $
          case [ names | Just names <- found ] of
            [] -> Nothing
            lists -> Just (concat lists)


first :: (a -> IO (Maybe b)) -> [a] -> IO (Maybe b)
first f items =
  case items of
    [] -> return Nothing
    x : rest ->
      do  found <- f x
          case found of
            Just _ -> return found
            Nothing -> first f rest
