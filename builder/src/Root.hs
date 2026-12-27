{-# LANGUAGE EmptyDataDecls #-}
module Root
  ( Root
  , pwd
  , findRoot
  --
  , Stuff
  , getStuff
  --
  , elm_json
  , manifestName
  , manifestConflict
  , src
  , readme
  , license
  --
  , details
  , interfaces
  , objects
  , elmi
  , elmo
  , typesFile
  , packageTypesFile
  , packageTypesDir
  --
  , Path(..)
  , toAbsolutePath
  , toRelativePath
  , toOriginalPath
  --
  , PROJECT
  , withRootLock
  , PACKAGES
  , withRegistryLock
  --
  , PackageCache
  , getPackageCache
  , registry
  , package
  , packageRoot
  --
  , getReplCache
  , getReplTmpRoot
  --
  , prepublishDir
  --
  , ElmHome(..)
  , getElmHome
  )
  where


import qualified Control.Exception as E
import qualified System.Directory as Dir
import qualified System.Exit as Exit
import qualified Firmiana.Dist as Dist
import qualified Firmiana.FsProblem as FsProblem
import qualified System.Environment as Env
import qualified Data.IORef as IORef
import qualified System.IO as IO
import qualified System.IO.Unsafe as Unsafe
import qualified System.FileLock as Lock
import qualified System.FilePath as FP
import System.FilePath ((</>), (<.>))

import qualified File
import qualified Firmiana.CacheName as CacheName
import qualified Firmiana.CacheStamp as CacheStamp
import qualified Firmiana.Flags as Flags

import qualified AST.Prim.Module as Module
import qualified Elm.Package as Pkg
import qualified Elm.Version as V



-- ROOT


-- FFI-a2 (FFI-D8): a project root remembers which manifest it has: `elm.json` (Elm compatible, Firmiana settings in its
-- "firmiana" object) or `firmiana.json` (a Firmiana-only project, same schema). Both in one directory is an error that
-- Outline.read reports (Exit.OutlineTwoManifests); the root is still found so that the error can be shown.
data Root = Root FilePath Manifest


data Manifest = ElmJson | FirmianaJson | BothManifests


pwd :: IO Root
pwd =
  do  dir <- FsProblem.currentDirectory
      Root dir <$> manifestIn dir


manifestIn :: FilePath -> IO Manifest
manifestIn dir =
  do  elm <- Dir.doesFileExist (dir </> "elm.json")
      fmn <- Dir.doesFileExist (dir </> "firmiana.json")
      return $
        case (elm, fmn) of
          (True, True) -> BothManifests
          (False, True) -> FirmianaJson
          _ -> ElmJson


findRoot :: IO (Maybe Root)
findRoot =
  do  dir <- FsProblem.currentDirectory
      findRootHelp (FP.splitDirectories dir)


findRootHelp :: [String] -> IO (Maybe Root)
findRootHelp dirs =
  case dirs of
    [] ->
      return Nothing

    _:_ ->
      do  let dir = FP.joinPath dirs
          elm <- Dir.doesFileExist (dir </> "elm.json")
          fmn <- Dir.doesFileExist (dir </> "firmiana.json")
          if elm || fmn
            then Just . Root dir <$> manifestIn dir
            else findRootHelp (init dirs)



-- STUFF


newtype Stuff = Stuff FilePath


getStuff :: Root -> IO Stuff
getStuff (Root root _) =
  do  suffix <- Flags.getStuffSuffix   -- Firmiana (G43)
      let dir = root </> "elm-stuff" </> (V.toChars V.compiler ++ suffix)
      Dir.createDirectoryIfMissing True dir
      return (Stuff dir)



-- PATHS


elm_json :: Root -> FilePath
src      :: Root -> FilePath
readme   :: Root -> FilePath
license  :: Root -> FilePath

elm_json root@(Root dir _) = dir </> manifestName root
src      (Root root _) = root </> "src"
readme   (Root root _) = root </> "README.md"
license  (Root root _) = root </> "LICENSE"


-- | the file name of the project's manifest: "elm.json" or "firmiana.json" (FFI-D8)
manifestName :: Root -> FilePath
manifestName (Root _ m) =
  case m of
    FirmianaJson -> "firmiana.json"
    _ -> "elm.json"


-- | True when the root has both an elm.json and a firmiana.json (an error, reported by Outline.read)
manifestConflict :: Root -> Bool
manifestConflict (Root _ m) =
  case m of
    BothManifests -> True
    _ -> False


details    :: Stuff -> FilePath
interfaces :: Stuff -> FilePath
objects    :: Stuff -> FilePath

details    (Stuff stuff) = stuff </> "d.dat"
interfaces (Stuff stuff) = stuff </> "i.dat"
objects    (Stuff stuff) = stuff </> "o.dat"


elmi :: Stuff -> Module.Name -> FilePath
elmo :: Stuff -> Module.Name -> FilePath

elmi (Stuff stuff) name = stuff </> CacheName.file name "elmi"
elmo (Stuff stuff) name = stuff </> CacheName.file name "elmo"


-- Firmiana: the type dump of one module (`--output=x.types`)
typesFile :: Stuff -> Module.Name -> FilePath
typesFile (Stuff stuff) name = stuff </> CacheName.file name "types"


-- Firmiana: the type dumps of package modules (typed mode recompiles packages)
packageTypesDir :: Stuff -> FilePath
packageTypesDir (Stuff stuff) = stuff </> "typed"


packageTypesFile :: Stuff -> Pkg.Name -> Module.Name -> FilePath
packageTypesFile stuff pkg name = packageTypesDir stuff </> Pkg.toUrl pkg </> CacheName.file name "types"



-- PATH


data Path
  = Absolute FilePath
  | Relative FilePath
  deriving (Eq)


toAbsolutePath :: Root -> Path -> FilePath
toAbsolutePath (Root root _) path =
  case path of
    Absolute dir -> dir
    Relative dir -> root </> dir


toRelativePath :: Root -> FilePath -> FilePath
toRelativePath (Root root _) path =
  FP.makeRelative root path


toOriginalPath :: Path -> FilePath
toOriginalPath path =
  case path of
    Absolute dir -> dir
    Relative dir -> dir



-- LOCK


data PROJECT


withRootLock :: Root -> (File.Writer t -> Stuff -> IO a) -> IO a
withRootLock root callback =
  File.withWriter $ \writer ->
    do  stuff@(Stuff dir) <- getStuff root
        Lock.withFileLock (dir </> "lock") Lock.Exclusive $ \_ ->
          do  CacheStamp.checkProject dir      -- CACHE-4: files of another Firmiana build are not read
              callback writer stuff



-- REGISTRY LOCK
--
-- PERF since many artifacts are guaranteed to be the same every time, maybe try
-- to find a way to write temporary files and then move them into place. If two
-- processes overwrite each other that should be okay.


data PACKAGES


withRegistryLock :: PackageCache -> (File.Writer PACKAGES -> IO a) -> IO a
withRegistryLock (PackageCache dir) callback =
  File.withWriter $ \writer ->
    Lock.withFileLock (dir </> "lock") Lock.Exclusive (\_ -> callback writer)



-- PACKAGE CACHES


newtype PackageCache = PackageCache FilePath


getPackageCache :: IO PackageCache
getPackageCache =
  PackageCache <$> getCacheDir "packages"


registry :: PackageCache -> FilePath
registry (PackageCache dir) =
  dir </> "registry.dat"


package :: PackageCache -> Pkg.Name -> V.Version -> FilePath
package (PackageCache dir) name version =
  dir </> Pkg.toFilePath name </> V.toChars version


packageRoot :: PackageCache -> Pkg.Name -> V.Version -> Root
packageRoot c p v =
  Root (package c p v) ElmJson



-- CACHE


getReplCache :: IO FilePath
getReplCache =
  getCacheDir "repl"


getReplTmpRoot :: IO Root
getReplTmpRoot =
  do  dir <- getCacheDir "repl"
      return $ Root (dir </> "tmp") ElmJson


getCacheDir :: FilePath -> IO FilePath
getCacheDir projectName =
  do  (ElmHome home) <- getElmHome
      let root = home </> V.toChars V.compiler </> projectName
      Dir.createDirectoryIfMissing True root
      return root



-- PUBLISH


prepublishDir :: Root -> (Root, FilePath)
prepublishDir (Root root _) =
    (Root dir ElmJson, dir)
  where
    dir = root </> "prepublish"



-- ELM HOME


newtype ElmHome =
  ElmHome FilePath


getElmHome :: IO ElmHome
getElmHome =
  do  firmianaHome <- Env.lookupEnv "FIRMIANA_HOME"
      elmHome <- Env.lookupEnv "ELM_HOME"
      home <-
        case (nonEmpty firmianaHome, nonEmpty elmHome) of
          (Just customHome, _) -> return customHome
          (Nothing, Just customHome) ->
            do  warnElmHome
                return customHome
          -- DIST-1: ~/.firmiana; Elm's ~/.elm is never used, so it is never written to
          (Nothing, Nothing) -> Dir.getAppUserDataDirectory (drop 1 Dist.defaultHomeName)
      checkHome home
      return (ElmHome home)


nonEmpty :: Maybe String -> Maybe String
nonEmpty m =
  case m of
    Just "" -> Nothing
    _ -> m


-- DIST-1: the home must exist and be writable (packages and the cache are written there); otherwise say so and stop
checkHome :: FilePath -> IO ()
checkHome home =
  do  result <- E.try (Dir.createDirectoryIfMissing True home >> probe) :: IO (Either E.IOException ())
      case result of
        Right () -> return ()
        Left e ->
          do  IO.hPutStrLn IO.stderr (Dist.explainHomeError home (show e))
              Exit.exitWith (Exit.ExitFailure 1)
  where
    probe =
      do  perms <- Dir.getPermissions home
          if Dir.writable perms then return () else ioError (userError "the directory is not writable")


-- R1: ELM_HOME is the deprecated fallback of FIRMIANA_HOME. The warning goes to an interactive stderr only, once per
-- process, so that captured output (the tests, differential runs against Elm) stays byte for byte as before.
warnElmHome :: IO ()
warnElmHome =
  do  first <- IORef.atomicModifyIORef' elmHomeWarned (\w -> (True, not w))
      tty <- IO.hIsTerminalDevice IO.stderr
      if first && tty
        then IO.hPutStrLn IO.stderr "warning: ELM_HOME is deprecated, set FIRMIANA_HOME instead (ELM_HOME is used because FIRMIANA_HOME is not set)"
        else return ()


{-# NOINLINE elmHomeWarned #-}
elmHomeWarned :: IORef.IORef Bool
elmHomeWarned =
  Unsafe.unsafePerformIO (IORef.newIORef False)

