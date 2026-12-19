module Lsp.Indexer
  ( write
  )
  where

-- L2: the part of the check child that writes, after `make` has built the project, the index (Lsp.Index) of each file that was
-- asked for. It type checks the module again with the interfaces that `make` wrote. A module that does not parse or check writes
-- nothing: the server keeps its last good index.

import qualified Control.Exception as E
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Map as Map
import qualified Data.Map.Strict as Strict
import qualified Data.NonEmptyList as NE
import qualified System.Directory as Dir
import System.FilePath ((</>), (<.>))
import qualified System.FilePath as FP
import qualified System.IO as IO

import qualified AST.Prim.Module as Module
import qualified AST.Source as Src
import qualified Canonicalize.Environment.PreludeVector as PreludeVector
import qualified Canonicalize.Mode as Mode
import qualified Compile
import qualified Elm.Details as Details
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified File
import qualified ThreadSafe.Fork as Fork
import qualified Ficus.ElmStrict as ElmStrict
import qualified Lsp.Index as Index
import Lsp.Index (Index(..), Spot(..), Target(..))
import qualified Lsp.Walk as Walk
import qualified Parse.Module as Parse
import qualified Reporting
import qualified Reporting.Render.Type.Localizer as Localizer
import qualified Root as R


data Project =
  Project
    { _stuff :: R.Stuff
    , _projectType :: Parse.ProjectType
    , _locals :: Map.Map Module.Name Details.Local
    , _foreigns :: Map.Map Module.Name Details.Foreign
    , _interfaces :: Map.Map ModuleName.Canonical I.DependencyInterface
    , _srcDirs :: [FilePath]
    , _cache :: R.PackageCache
    , _versions :: Map.Map Pkg.Name V.Version
    }


-- | `write outDir files`, in the project directory (the current one): one file `N.idx` in outDir for each file that checks
write :: FilePath -> [FilePath] -> IO ()
write outDir files =
  do  maybeRoot <- R.findRoot
      case maybeRoot of
        Nothing ->
          return ()

        Just root ->
          R.withRootLock root $ \writer stuff ->
            do  loaded <- Details.load writer Reporting.silent root stuff
                case loaded of
                  Left _ ->
                    return ()

                  Right details ->
                    do  project <- openProject root stuff details
                        mapM_ (one project outDir) (zip [ (0 :: Int) .. ] files)


openProject :: R.Root -> R.Stuff -> Details.Details -> IO Project
openProject root stuff details@(Details.Details _ valid _ locals foreigns _) =
  do  interfaces <- Fork.await =<< Details.loadInterfaces stuff details
      cache <- R.getPackageCache
      (projectType, srcDirs, versions) <-
        case valid of
          Details.ValidPkg pkg _ solved ->
            return (Parse.Package pkg, [ R.toAbsolutePath root (R.Relative "src") ], solved)

          Details.ValidApp dirs ->
            do  outline <- Outline.read root
                let found =
                      case outline of
                        Right (Outline.App (Outline.AppOutline _ _ direct indirect testDirect testIndirect)) ->
                          Map.unions [ direct, indirect, testDirect, testIndirect ]
                        _ ->
                          Map.empty
                return (Parse.Application, map (R.toAbsolutePath root) (NE.toList dirs), found)
      return (Project stuff projectType locals foreigns (maybe Map.empty id interfaces) srcDirs cache versions)


one :: Project -> FilePath -> (Int, FilePath) -> IO ()
one project outDir (number, path) =
  do  result <- E.try (indexOf project path)
      case result of
        Left problem ->
          IO.hPutStrLn IO.stderr ("ficus lsp: no index of " ++ path ++ ": " ++ show (problem :: E.SomeException))

        Right Nothing ->
          return ()

        Right (Just index) ->
          B.writeFile (outDir </> show number <.> "idx") (Index.encode index)


pkgOf :: Parse.ProjectType -> Pkg.Name
pkgOf projectType =
  case projectType of
    Parse.Package pkg -> pkg
    Parse.Application -> Pkg.dummyName


indexOf :: Project -> FilePath -> IO (Maybe Index)
indexOf project path =
  do  bytes <- File.readUtf8 path
      let fic = FP.takeExtension path == ".fic"
      parsed <- ElmStrict.parse fic (ElmStrict.isElmModule fic) (_projectType project) bytes
      case fmap (if fic then PreludeVector.addSoftImport bytes else id) parsed of
        Left _ ->
          return Nothing

        Right modul@(Src.Module _ _ _ imports _ _ _ _ _) ->
          do  found <- mapM (interface project . Src.getImportName) imports
              let ifaces = Map.fromList [ entry | Just entry <- found ]
              let pkg = pkgOf (_projectType project)
              case Compile.canonicalize (Mode.Mode fic False fic) pkg ifaces modul of
                Left _ ->
                  return Nothing

                Right canonical ->
                  case Compile.typeCheckTyped ifaces modul canonical of
                    Left _ ->
                      return Nothing

                    Right (annotations, typed) ->
                      do  let source = BU.toString bytes
                          let localizer = Localizer.fromModule modul
                          let found2 = Walk.spots localizer canonical annotations typed source
                          resolved <- resolveAll project path found2
                          let missing = Walk.unannotated localizer canonical (map Src.getImportName imports) annotations source
                          return (Just (Index path source (Walk.definitions modul) resolved missing))


interface :: Project -> Module.Name -> IO (Maybe (Module.Name, I.Interface))
interface (Project stuff _ locals foreigns interfaces _ _ _) name =
  if Map.member name locals
    then
      do  found <- File.readBytes I.dInterface (R.elmi stuff name)
          return (fmap ((,) name) found)
    else
      return $
        case Map.lookup name foreigns of
          Just (Details.Foreign pkg _) ->
            case Map.lookup (ModuleName.Canonical pkg name) interfaces of
              Just (I.Public iface) -> Just (name, iface)
              _ -> Nothing

          Nothing ->
            Nothing


-- | the module of each target as its file; a module with no file on disk gives no target
resolveAll :: Project -> FilePath -> [Spot ModuleName.Canonical] -> IO [Spot [Char]]
resolveAll project own found =
  do  let homes = Map.fromList [ (home, ()) | Spot _ _ _ (There home _) <- found ]
      files <- Strict.traverseWithKey (\home _ -> moduleFile project own home) homes
      return (map (resolve files) found)


resolve :: Map.Map ModuleName.Canonical (Maybe FilePath) -> Spot ModuleName.Canonical -> Spot [Char]
resolve files (Spot range label tipe target) =
  Spot range label tipe $
    case target of
      Here there -> Here there
      NoTarget -> NoTarget
      There home name ->
        case Map.lookup home files of
          Just (Just path) -> There path name
          _ -> NoTarget


moduleFile :: Project -> FilePath -> ModuleName.Canonical -> IO (Maybe FilePath)
moduleFile project own (ModuleName.Canonical pkg name) =
  if pkg == pkgOf (_projectType project)
    then
      case Map.lookup name (_locals project) of
        Just (Details.Local path _ _ _ _ _) ->
          return (Just path)

        Nothing ->
          -- a module of the file that was checked has no entry when `make` took it as a root outside the source directories
          if Module.toFilePath name == FP.takeBaseName own
            then return (Just own)
            else firstFile (_srcDirs project) name
    else
      case Map.lookup pkg (_versions project) of
        Just version -> firstFile [ R.package (_cache project) pkg version </> "src" ] name
        Nothing -> return Nothing


firstFile :: [FilePath] -> Module.Name -> IO (Maybe FilePath)
firstFile dirs name =
  search [ dir </> Module.toFilePath name <.> ext | dir <- dirs, ext <- [ "elm", "fic" ] ]
  where
    search paths =
      case paths of
        [] -> return Nothing
        path : rest ->
          do  exists <- Dir.doesFileExist path
              if exists then return (Just path) else search rest
