{-# LANGUAGE BangPatterns, OverloadedStrings, TemplateHaskell #-}
module Elm.Details
  ( Details(..)
  , BuildID, zero, buildNumber
  , ValidOutline(..)
  , Local(..)
  , Foreign(..)
  , load
  , loadObjects
  , loadInterfaces
  , verifyInstall
  --
  , eDetails, dDetails
  )
  where


import Control.Monad (liftM, liftM2, liftM3)
import Data.Coerce (coerce)
import qualified Data.Either as Either
import qualified Firmiana.Timings as Timings
import qualified Data.Map as Map
import qualified Data.Map.Utils as Map
import qualified Data.Map.Merge.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.NonEmptyList as NE
import qualified Data.OneOrMore as OneOrMore
import qualified Data.Set as Set
import qualified Data.Utf8 as Utf8
import qualified Data.List as List
import Data.Word (Word64)
import qualified System.Directory as Dir
import System.FilePath ((</>), (<.>))
import System.IO (hPutStrLn, stderr)

import qualified Bytes.Decode as D
import qualified Bytes.Encode as E
import qualified Crash
import qualified Control.Exception as Exception
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as BB
import qualified Data.ByteString.Lazy as BL
import qualified ThreadSafe.Cell as Cell
import qualified ThreadSafe.Fork as Fork

import qualified AST.Canonical as Can
import qualified AST.Source as Src
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified Canonicalize.Mode as Mode
import qualified Compile
import qualified Deps.Registry as Registry
import qualified Deps.Solver as Solver
import qualified Deps.Website as Website
import qualified Firmiana.GitPackages as GitPackages
import qualified Elm.Constraint as Con
import qualified Elm.Docs as Docs
import qualified Elm.Interface as I
import qualified Elm.Kernel as Kernel
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Outline as Outline
import qualified Firmiana.BackendMark as BackendMark
import qualified Firmiana.CacheStamp as CacheStamp
import qualified Firmiana.FmnPackage as FmnPackage
import qualified Firmiana.IfaceMark as IfaceMark
import qualified Firmiana.Manifest as Manifest
import qualified Firmiana.ParserCompat as ParserCompat
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Firmiana.CorePackages as CorePackages
import qualified Firmiana.Flags as Flags
import qualified Firmiana.TypesFile as TypesFile
import qualified File
import qualified Http
import qualified Json.Decode as JD
import qualified Json.Encode as JE
import qualified Parse.Module as Parse
import qualified Reporting
import qualified Reporting.Annotation as A
import qualified Reporting.Doc as RDoc
import qualified Reporting.Error.Syntax as Syntax
import qualified Reporting.Render.Code as Code
import qualified Reporting.Report as Report
import qualified Reporting.Exit as Exit
import qualified Reporting.Exit.FmnPackage as FmnProblem
import qualified Reporting.Task as Task
import qualified Root as R



-- DETAILS


data Details =
  Details
    { _outlineTime :: File.Time
    , _outline :: ValidOutline
    , _buildID :: BuildID
    , _locals :: Map.Map Module.Name Local
    , _foreigns :: Map.Map Module.Name Foreign
    , _extras :: Extras
    }


newtype BuildID = BuildID Word64
  deriving (Eq, Ord)


zero :: BuildID
zero =
  BuildID 0


buildNumber :: BuildID -> Word64
buildNumber (BuildID n) =
  n


data ValidOutline
  = ValidApp (NE.List R.Path)
  | ValidPkg Pkg.Name [Module.Name] (Map.Map Pkg.Name V.Version {- for docs in reactor -})


-- NOTE: we need two ways to detect if a file must be recompiled:
--
-- (1) _time is the modification time from the last time we compiled the file.
-- By checking EQUALITY with the current modification time, we can detect file
-- saves and `git checkout` of previous versions. Both need a recompile.
--
-- (2) _lastChange is the BuildID from the last time a new interface file was
-- generated, and _lastCompile is the BuildID from the last time the file was
-- compiled. These may be different if a file is recompiled but the interface
-- stayed the same. When the _lastCompile is LESS THAN the _lastChange of any
-- imports, we need to recompile. This can happen when a project has multiple
-- entrypoints and some modules are compiled less often than their imports.
--
data Local =
  Local
    { _path :: FilePath
    , _time :: File.Time
    , _deps :: [Module.Name]
    , _main :: Bool
    , _lastChange :: BuildID
    , _lastCompile :: BuildID
    }


data Foreign =
  Foreign Pkg.Name [Pkg.Name]


data Extras
  = ArtifactsCached
  | ArtifactsFresh Interfaces Opt.GlobalGraph


type Interfaces =
  Map.Map ModuleName.Canonical I.DependencyInterface



-- LOAD ARTIFACTS


loadObjects :: R.Stuff -> Details -> IO (Fork.SafeMVar (Maybe Opt.GlobalGraph))
loadObjects stuff (Details _ _ _ _ _ extras) =
  case extras of
    ArtifactsFresh _ o -> Fork.cached $ Just o
    ArtifactsCached    -> Fork.fork_  $ File.readBytes Opt.dGlobalGraph (R.objects stuff)


loadInterfaces :: R.Stuff -> Details -> IO (Fork.SafeMVar (Maybe Interfaces))
loadInterfaces stuff (Details _ _ _ _ _ extras) =
  case extras of
    ArtifactsFresh i _ -> Fork.cached $ Just i
    ArtifactsCached    -> Fork.fork_  $ File.readBytes (D.dict32 ModuleName.dCanonical I.dDependencyInterface) (R.interfaces stuff)



-- VERIFY INSTALL -- used by Install


verifyInstall :: File.Writer R.PROJECT -> R.Root -> R.Stuff -> Solver.Env -> Outline.Outline -> IO (Either Exit.Details ())
verifyInstall writer root stuff (Solver.Env cache manager connection registry) outline =
  do  time <- File.getTime (R.elm_json root)
      let key = Reporting.ignorer
      let env = Env key stuff cache manager connection registry
      case outline of
        Outline.Pkg pkg -> Task.run (verifyPkg writer env time pkg >> return ())
        Outline.App app -> Task.run (verifyApp writer env time app >> return ())



-- LOAD -- used by Make, Repl, Reactor


load :: File.Writer R.PROJECT -> Reporting.Style -> R.Root -> R.Stuff -> IO (Either Exit.Details Details)
load writer style root stuff =
  do  newTime <- File.getTime (R.elm_json root)
      -- Firmiana: typed output (`--output=x.types`) recompiles packages from
      -- source, so the cached details are not used and the old dumps go.
      -- PKG-FMN: nor does a build to JavaScript use the details that a build to C left: the objects of the packages beside them were
      -- not elaborated for JavaScript (Firmiana.BackendMark), and packages that are only indirect count as direct in them (verifyApp).
      typedOutput <- Flags.getTypedOutput
      cDetails <- if typedOutput then return False else BackendMark.jsStale stuff
      maybeDetails <-
        if typedOutput
          then
            do  BackendMark.recordC stuff
                stale <- Dir.doesDirectoryExist (R.packageTypesDir stuff)
                if stale then Dir.removeDirectoryRecursive (R.packageTypesDir stuff) else return ()
                return Nothing
          else if cDetails then return Nothing else CacheStamp.readStamped dDetails (R.details stuff)
      case maybeDetails of
        Nothing ->
          generate writer style root stuff newTime

        Just details@(Details oldTime _ (BuildID n) _ _ _) ->
          if oldTime == newTime && not (R.manifestConflict root)   -- FFI-a2: the conflict is reported by Outline.read
          then
            do  newer <- IfaceMark.newerThan stuff n          -- Firmiana (FIX-tyext, #2368)
                return $ Right $
                  case newer of
                    Nothing -> details { _buildID = BuildID (n + 1) }
                    Just m -> details { _buildID = BuildID (m + 1), _locals = Map.empty }
          else generate writer style root stuff newTime



-- GENERATE


generate :: File.Writer R.PROJECT -> Reporting.Style -> R.Root -> R.Stuff -> File.Time -> IO (Either Exit.Details Details)
generate writer style root stuff time =
  Reporting.trackDetails style $ \key ->
    do  IfaceMark.clear stuff                                    -- Firmiana (FIX-tyext)
        result <- initEnv key root stuff
        case result of
          Left exit ->
            return (Left exit)

          Right (env, outline) ->
            case outline of
              Outline.Pkg pkg -> Task.run (verifyPkg writer env time pkg)
              Outline.App app -> Task.run (verifyApp writer env time app)



-- ENV


data Env =
  Env
    { _key :: Reporting.DKey
    , _stuff :: R.Stuff
    , _cache :: R.PackageCache
    , _manager :: Http.Manager
    , _connection :: Solver.Connection
    , _registry :: Registry.Registry
    }


initEnv :: Reporting.DKey -> R.Root -> R.Stuff -> IO (Either Exit.Details (Env, Outline.Outline))
initEnv key root stuff =
  do  -- T5-A5: the registry is read after the outline (it was a fork that a bad outline never awaited)
      eitherOutline <- Outline.read root
      case eitherOutline of
        Left problem ->
          return $ Left $ Exit.DetailsBadOutline problem

        Right outline ->
          do  maybeEnv <- Solver.initEnv
              case maybeEnv of
                Left problem ->
                  return $ Left $ Exit.DetailsCannotGetRegistry problem

                Right (Solver.Env cache manager connection registry0) ->
                  do  registry <- GitPackages.addLocked root registry0     -- REG-R1: the git packages of firmiana.lock
                      return $ Right (Env key stuff cache manager connection registry, outline)



-- VERIFY PROJECT


type Task a = Task.Task Exit.Details a


verifyPkg :: File.Writer R.PROJECT -> Env -> File.Time -> Outline.PkgOutline -> Task Details
verifyPkg writer env time (Outline.PkgOutline pkg _ _ _ exposed direct testDirect elm) =
  if Con.goodElm elm
  then
    do  solution <- verifyConstraints env =<< union noDups direct testDirect
        let exposedList = Outline.flattenExposed exposed
        let exactDeps = Map.map (\(Solver.Details v _) -> v) solution -- for pkg docs in reactor
        verifyDependencies writer env time (ValidPkg pkg exposedList exactDeps) solution direct
  else
    Task.throw $ Exit.DetailsBadElmInPkg elm


verifyApp :: File.Writer R.PROJECT -> Env -> File.Time -> Outline.AppOutline -> Task Details
verifyApp writer env time outline@(Outline.AppOutline elmVersion srcDirs direct _ _ _) =
  if elmVersion == V.compiler
  then
    do  stated <- checkAppDeps outline
        actual <- verifyConstraints env (Map.map Con.exactly stated)
        -- Firmiana (L42): the overlays of elm/json, elm/bytes, elm/parser, elm/random, elm/regex, elm/time (E2), elm/virtual-dom (DOM-b), elm/browser and elm/url (DOM-d) import the
        -- package, which an application that reaches it only through another package lists as indirect: for a build to C (or
        -- `.mono`) these count as direct here, so that their interfaces are public. Build.checkModule lets only the overlay
        -- modules import them (Flags.getOverlayOnlyPkgs): for the program Elm's rule is unchanged.
        promote <- Task.io Flags.getKeepModules
        let overlayPkgs = Map.map (const ()) (Map.filterWithKey (\k _ -> Pkg.toChars k `elem` ["elm/json", "elm/bytes", "elm/parser", "elm/random", "elm/regex", "elm/time", "elm/virtual-dom", "elm/browser", "elm/url"]) actual)
        let directDeps = if promote then Map.union (Map.map (const ()) direct) overlayPkgs else Map.map (const ()) direct
        Task.io (Flags.setOverlayOnlyPkgs (if promote then map Pkg.toChars (Map.keys (Map.difference overlayPkgs direct)) else []))
        if Map.size stated == Map.size actual
          then verifyDependencies writer env time (ValidApp srcDirs) actual directDeps
          else Task.throw $ Exit.DetailsHandEditedDependencies
  else
    Task.throw $ Exit.DetailsBadElmInAppOutline elmVersion


checkAppDeps :: Outline.AppOutline -> Task (Map.Map Pkg.Name V.Version)
checkAppDeps (Outline.AppOutline _ _ direct indirect testDirect testIndirect) =
  do  x <- union allowEqualDups indirect testDirect
      y <- union noDups direct testIndirect
      union noDups x y



-- VERIFY CONSTRAINTS


verifyConstraints :: Env -> Map.Map Pkg.Name Con.Constraint -> Task (Map.Map Pkg.Name Solver.Details)
verifyConstraints (Env _ _ cache _ connection registry) constraints =
  do  result <- Task.io $ Solver.verify cache connection registry constraints
      case result of
        Solver.Ok details        -> return details
        Solver.NoSolution        -> Task.throw $ Exit.DetailsNoSolution
        Solver.NoOfflineSolution -> Task.throw $ Exit.DetailsNoOfflineSolution
        Solver.Err exit          -> Task.throw $ Exit.DetailsSolverProblem exit



-- UNION


union :: (Ord k) => (k -> v -> v -> Task v) -> Map.Map k v -> Map.Map k v -> Task (Map.Map k v)
union tieBreaker deps1 deps2 =
  Map.mergeA Map.preserveMissing Map.preserveMissing (Map.zipWithAMatched tieBreaker) deps1 deps2


noDups :: k -> v -> v -> Task v
noDups _ _ _ =
  Task.throw Exit.DetailsHandEditedDependencies


allowEqualDups :: (Eq v) => k -> v -> v -> Task v
allowEqualDups _ v1 v2 =
  if v1 == v2
  then return v1
  else Task.throw Exit.DetailsHandEditedDependencies



-- VERIFY DEPENDENCIES


verifyDependencies :: File.Writer R.PROJECT -> Env -> File.Time -> ValidOutline -> Map.Map Pkg.Name Solver.Details -> Map.Map Pkg.Name a -> Task Details
verifyDependencies writer env@(Env key stuff cache _ _ _) time outline solution directDeps =
  Task.eio id $
  do  Reporting.report key (Reporting.DStart (Map.size solution))
      mvar <- Cell.newEmpty
      mvars <- R.withRegistryLock cache $ \pkg_writer ->
        Fork.forkWithKey Pkg.toChars (verifyDep pkg_writer env mvar solution) solution
      Cell.put mvar mvars
      deps <- traverse Fork.await mvars
      case sequence deps of
        Left _ ->
          do  home <- R.getElmHome
              return $ Left $ Exit.DetailsBadDeps home $
                Maybe.catMaybes $ Either.lefts $ Map.elems deps

        Right artifacts ->
          let
            objs = Map.foldr addObjects Opt.empty artifacts
            ifaces = Map.foldrWithKey (addInterfaces directDeps) Map.empty artifacts
            foreigns = Map.map (OneOrMore.destruct Foreign) $ Map.foldrWithKey gatherForeigns Map.empty $ Map.intersection artifacts directDeps
            details = Details time outline zero Map.empty foreigns (ArtifactsFresh ifaces objs)
          in
          do  CacheStamp.writeWhole_ writer (R.objects    stuff) Opt.eGlobalGraph objs
              CacheStamp.writeWhole_ writer (R.interfaces stuff) (E.dict32 ModuleName.eCanonical I.eDependencyInterface) ifaces
              CacheStamp.writeStamped_ writer (R.details    stuff) eDetails details
              return (Right details)


addObjects :: Artifacts -> Opt.GlobalGraph -> Opt.GlobalGraph
addObjects (Artifacts _ objs) graph =
  Opt.addGlobalGraph objs graph


addInterfaces :: Map.Map Pkg.Name a -> Pkg.Name -> Artifacts -> Interfaces -> Interfaces
addInterfaces directDeps pkg (Artifacts ifaces _) dependencyInterfaces =
  Map.union dependencyInterfaces $ Map.mapKeysMonotonic (ModuleName.Canonical pkg) $
    if Map.member pkg directDeps
      then ifaces
      else Map.map I.privatize ifaces


gatherForeigns :: Pkg.Name -> Artifacts -> Map.Map Module.Name (OneOrMore.OneOrMore Pkg.Name) -> Map.Map Module.Name (OneOrMore.OneOrMore Pkg.Name)
gatherForeigns pkg (Artifacts ifaces _) foreigns =
  let
    isPublic di =
      case di of
        I.Public _      -> Just (OneOrMore.one pkg)
        I.Private _ _ _ -> Nothing
  in
  Map.unionWith OneOrMore.more foreigns (Map.mapMaybe isPublic ifaces)



-- VERIFY DEPENDENCY


data Artifacts =
  Artifacts
    { _ifaces :: Map.Map Module.Name I.DependencyInterface
    , _objects :: Opt.GlobalGraph
    }


type Dep =
  Either (Maybe Exit.DetailsBadDep) Artifacts


verifyDep :: File.Writer R.PACKAGES -> Env -> Cell.Cell (Map.Map Pkg.Name (Fork.SafeMVar Dep)) -> Map.Map Pkg.Name Solver.Details -> Pkg.Name -> Solver.Details -> IO Dep
verifyDep writer (Env key stuff cache manager _ _) depsMVar solution pkg details@(Solver.Details vsn directDeps) =
  do  typedOutput <- Flags.getTypedOutput
      let typed = if typedOutput then Just stuff else Nothing
      let fingerprint = Map.intersectionWith (\(Solver.Details v _) _ -> v) solution directDeps
      exists <- Dir.doesDirectoryExist (R.package cache pkg vsn </> "src")
      if exists
        then
          do  Reporting.report key Reporting.DCached
              maybeCache <-
                if typedOutput
                  then return Nothing
                  else CacheStamp.readStamped dArtifactCache (artifactsPath cache pkg vsn)
              case maybeCache of
                Nothing ->
                  build writer key cache typed depsMVar pkg details fingerprint Set.empty

                Just (ArtifactCache fingerprints artifacts) ->
                  if Set.member fingerprint fingerprints
                    then Reporting.report key Reporting.DBuilt >> return (Right artifacts)
                    else build writer key cache typed depsMVar pkg details fingerprint fingerprints
        else
          do  Reporting.report key Reporting.DRequested
              result <- downloadPackage cache manager pkg vsn
              case result of
                Left problem ->
                  do  Reporting.report key (Reporting.DFailed pkg vsn)
                      return $ Left $ Just $ Exit.BD_BadDownload pkg vsn problem

                Right () ->
                  do  Reporting.report key (Reporting.DReceived pkg vsn)
                      build writer key cache typed depsMVar pkg details fingerprint Set.empty



-- ARTIFACT CACHE


data ArtifactCache =
  ArtifactCache
    { _fingerprints :: Set.Set Fingerprint
    , _artifacts :: Artifacts
    }


type Fingerprint =
  Map.Map Pkg.Name V.Version



-- BUILD


-- Firmiana (CACHE-1): the compiled package, in a file of Firmiana's own. The package cache is shared with Elm (sources, docs.json,
-- registry.dat); Elm's artifacts.dat is neither read nor written, so that nothing Firmiana compiles reaches an Elm build.
artifactsPath :: R.PackageCache -> Pkg.Name -> V.Version -> FilePath
artifactsPath cache pkg vsn =
  R.package cache pkg vsn </> "artifacts-firmiana.dat"


build :: File.Writer R.PACKAGES -> Reporting.DKey -> R.PackageCache -> Maybe R.Stuff -> Cell.Cell (Map.Map Pkg.Name (Fork.SafeMVar Dep)) -> Pkg.Name -> Solver.Details -> Fingerprint -> Set.Set Fingerprint -> IO Dep
build writer key cache typed depsMVar pkg (Solver.Details vsn _) f fs =
  do  eitherOutline <- Outline.read (R.packageRoot cache pkg vsn)
      -- FFI-a2: a dependency whose manifest has "firmiana"."c-ffi" is refused (packages carrying C come in FFI-a3)
      carries <- Manifest.carriesC (R.elm_json (R.packageRoot cache pkg vsn))
      case eitherOutline of
        Right _ | carries ->
          do  Reporting.report key Reporting.DBroken
              return $ Left $ Just $ Exit.BD_CarriesC pkg vsn

        Left _ ->
          do  Reporting.report key Reporting.DBroken
              return $ Left $ Just $ Exit.BD_BadBuild pkg vsn f

        Right (Outline.App _) ->
          do  Reporting.report key Reporting.DBroken
              return $ Left $ Just $ Exit.BD_BadBuild pkg vsn f

        Right (Outline.Pkg (Outline.PkgOutline _ _ _ _ exposed deps _ _)) ->
          do  allDeps <- Cell.read depsMVar
              directDeps <- traverse Fork.await (Map.intersection allDeps deps)
              case sequence directDeps of
                Left _ ->
                  do  Reporting.report key Reporting.DBroken
                      return $ Left $ Nothing

                Right directArtifacts ->
                  do  -- Firmiana (G43): in a build to C a core package replaces the Elm package of the same name (version inside its range)
                      useCore <- Flags.getCorePackages
                      keep <- Flags.getKeepModules
                      src <-
                        case (typed, CorePackages.substitute pkg vsn) of
                          (Just st, Just core) | useCore && keep ->
                            do  dir <- CorePackages.writeSource (R.packageTypesDir st) pkg core
                                hPutStrLn stderr ("Firmiana: " ++ Pkg.toChars pkg ++ " " ++ V.toChars vsn ++ " is replaced by the core package")
                                return dir
                          _ -> return (R.package cache pkg vsn </> "src")
                      let foreignDeps = gatherForeignInterfaces directArtifacts
                      -- Firmiana (COMPAT-a C1): elm/parser 1.0.0's Parser.Advanced, public for the parser overlay (Firmiana.ParserCompat)
                      exposedDict <- ParserCompat.exposedFor keep pkg (Map.fromKeys (\_ -> ()) (Outline.flattenExposed exposed))
                      docsStatus <- if Maybe.isJust typed then return DocsNotNeeded else getDocsStatus cache pkg vsn
                      let finish results =
                            let
                              path = artifactsPath cache pkg vsn
                              ifaces = gatherInterfaces exposedDict results
                              objects = gatherObjects results
                              artifacts = Artifacts ifaces objects
                              fingerprints = Set.insert f fs
                            in
                            do  if Maybe.isJust typed
                                  then return ()
                                  else
                                    do  writeDocs writer cache pkg vsn docsStatus results
                                        CacheStamp.writeStamped writer path eArtifactCache (ArtifactCache fingerprints artifacts)
                                Reporting.report key Reporting.DBuilt
                                return (Right artifacts)
                      -- PKG-FMN: a package with a .fmn module is compiled by Firmiana.FmnPackage; every other one as before
                      hasFmn <- FmnPackage.hasFmn src
                      if hasFmn then buildFmn (fmap (\stuff -> (writer, stuff)) typed) (R.packageRoot cache pkg vsn) pkg src directArtifacts exposedDict docsStatus >>= either (\problem -> Reporting.report key Reporting.DBroken >> return (Left (Just (Exit.BD_Fmn pkg vsn problem)))) finish else do
                       mvar <- Cell.newEmpty
                       mvars <- Fork.forkWithKey Module.toContext (crawlModule foreignDeps mvar pkg src docsStatus) exposedDict
                       Cell.put mvar mvars
                       mapM_ Fork.await mvars
                       maybeStatuses <- traverse Fork.await =<< Cell.read mvar
                       let surrogates = [ (name, report) | (name, Just (SSurrogate report)) <- Map.toAscList maybeStatuses ]
                       case if null surrogates then sequence maybeStatuses else Nothing of
                         Nothing ->
                           do  Reporting.report key Reporting.DBroken
                               return (Left (Just (badBuild surrogates pkg vsn f)))

                         Just statuses ->
                           do  rmvar <- Cell.newEmpty
                               rmvars <- Fork.forkWithKey Module.toContext (compile (fmap (\stuff -> (writer, stuff)) typed) pkg rmvar) statuses
                               Cell.put rmvar rmvars
                               maybeResults <- traverse Fork.await rmvars
                               case sequence maybeResults of
                                 Nothing ->
                                   do  Reporting.report key Reporting.DBroken
                                       return $ Left $ Just $ Exit.BD_BadBuild pkg vsn f

                                 Just results ->
                                   finish results


-- PKG-FMN: the modules of a package that has a .fmn module (Firmiana.FmnPackage), as the results of `compile`
buildFmn :: Maybe (File.Writer R.PACKAGES, R.Stuff) -> R.Root -> Pkg.Name -> FilePath -> Map.Map Pkg.Name Artifacts -> Map.Map Module.Name () -> DocsStatus -> IO (Either FmnProblem.Problem (Map.Map Module.Name Result))
buildFmn typed root pkg src directArtifacts exposed docsStatus =
  do  keep <- Flags.getKeepModules
      result <-
        FmnPackage.build $
          FmnPackage.Request
            { FmnPackage._package = pkg
            , FmnPackage._root = root
            , FmnPackage._src = src
            , FmnPackage._packages = Map.keys directArtifacts
            , FmnPackage._foreigns =
                Map.fromListWith (flip (++))
                  [ (name, [(home, iface)]) | (home, Artifacts ifaces _) <- Map.toAscList directArtifacts, (name, I.Public iface) <- Map.toAscList ifaces ]
            , FmnPackage._exposed = Map.keys exposed
            , FmnPackage._docs = case docsStatus of { DocsNeeded -> True; DocsNotNeeded -> False }
            , FmnPackage._toC = Maybe.isJust typed && keep
            , FmnPackage._typed = fmap (\(writer, stuff) name -> TypesFile.write False writer (R.packageTypesFile stuff pkg name) name) typed
            }
      case result of
        Left problem ->
          return (Left problem)

        Right built ->
          Right <$> traverse (\(FmnPackage.Built iface objects docs) -> fmap (\forced -> RLocal forced objects docs) (forceInterface iface)) built



-- GATHER


gatherObjects :: Map.Map Module.Name Result -> Opt.GlobalGraph
gatherObjects results =
  Map.foldrWithKey addLocalGraph Opt.empty results


addLocalGraph :: Module.Name -> Result -> Opt.GlobalGraph -> Opt.GlobalGraph
addLocalGraph name status graph =
  case status of
    RLocal _ objs _ -> Opt.addLocalGraph objs graph
    RForeign _      -> graph
    RKernelLocal cs -> Opt.addKernel (Module.getKernel name) cs graph
    RKernelForeign  -> graph


gatherInterfaces :: Map.Map Module.Name () -> Map.Map Module.Name Result -> Map.Map Module.Name I.DependencyInterface
gatherInterfaces exposed artifacts =
  let
    onLeft  = Map.mapMissing (\_ -> $(Crash.crash 'gatherInterfaces) "compiler bug")
    onRight = Map.mapMaybeMissing     (\_    iface -> toLocalInterface I.private iface)
    onBoth  = Map.zipWithMaybeMatched (\_ () iface -> toLocalInterface I.public  iface)
  in
  Map.merge onLeft onRight onBoth exposed artifacts


toLocalInterface :: (I.Interface -> a) -> Result -> Maybe a
toLocalInterface func result =
  case result of
    RLocal iface _ _ -> Just (func iface)
    RForeign _       -> Nothing
    RKernelLocal _   -> Nothing
    RKernelForeign   -> Nothing



-- GATHER FOREIGN INTERFACES


data ForeignInterface
  = ForeignAmbiguous
  | ForeignSpecific I.Interface


gatherForeignInterfaces :: Map.Map Pkg.Name Artifacts -> Map.Map Module.Name ForeignInterface
gatherForeignInterfaces directArtifacts =
    Map.map (OneOrMore.destruct finalize) $
      Map.foldrWithKey gather Map.empty directArtifacts
  where
    finalize :: I.Interface -> [I.Interface] -> ForeignInterface
    finalize i is =
      case is of
        [] -> ForeignSpecific i
        _:_ -> ForeignAmbiguous

    gather :: Pkg.Name -> Artifacts -> Map.Map Module.Name (OneOrMore.OneOrMore I.Interface) -> Map.Map Module.Name (OneOrMore.OneOrMore I.Interface)
    gather _ (Artifacts ifaces _) buckets =
      Map.unionWith OneOrMore.more buckets (Map.mapMaybe isPublic ifaces)

    isPublic :: I.DependencyInterface -> Maybe (OneOrMore.OneOrMore I.Interface)
    isPublic di =
      case di of
        I.Public iface  -> Just (OneOrMore.one iface)
        I.Private _ _ _ -> Nothing



-- CRAWL


type StatusDict =
  Map.Map Module.Name (Fork.SafeMVar (Maybe Status))


data Status
  = SLocal DocsStatus (Map.Map Module.Name ()) Src.Module
  | SOverlay DocsStatus (Map.Map Module.Name ()) Src.Module      -- a module of the Firmiana overlay, compiled as `author/project` (FIX2)
  | SForeign I.Interface
  | SKernelLocal [Kernel.Chunk]
  | SKernelForeign
  | SSurrogate Report.Report        -- ERR-1: a surrogate error (noteSurrogate): the package does not build


crawlModule :: Map.Map Module.Name ForeignInterface -> Cell.Cell StatusDict -> Pkg.Name -> FilePath -> DocsStatus -> Module.Name -> () -> IO (Maybe Status)
crawlModule foreignDeps mvar pkg src docsStatus name () =
  do  let path = src </> Module.toFilePath name <.> "elm"
      exists <- File.exists path
      case Map.lookup name foreignDeps of
        Just ForeignAmbiguous ->
          return Nothing

        Just (ForeignSpecific iface) ->
          if exists
          then return Nothing
          else return (Just (SForeign iface))

        Nothing ->
          if exists then
            crawlFile foreignDeps mvar pkg src docsStatus name path

          else if Pkg.isKernel pkg && Module.isKernel name then
            crawlKernel foreignDeps mvar pkg src name

          else
            crawlOverlay foreignDeps mvar pkg src docsStatus name


-- Firmiana (FIX2): a package of a build to C may import a module that Firmiana adds to the core library (the overlay directory: Vector).
-- It is searched for only when the package has no module of that name and no dependency exposes one (the yield rule of Build.crawlModule
-- holds here too). The module is compiled as part of the package but under the name of the application's dummy package, so that its
-- types and definitions are those of the module `Vector` that the program itself imports (the ids of Firmiana.Mono.Overlay are
-- `author/project:Vector.*`): the types of the package and of the program agree. A package with a .fmn module does not come here (PKG-FMN: Firmiana.FmnPackage).
crawlOverlay :: Map.Map Module.Name ForeignInterface -> Cell.Cell StatusDict -> Pkg.Name -> FilePath -> DocsStatus -> Module.Name -> IO (Maybe Status)
crawlOverlay foreignDeps mvar pkg src docsStatus name =
  do  extra <- Flags.getExtraSrcDir
      case extra of
        Nothing ->
          return Nothing

        Just dir ->
          do  let path = dir </> Module.toFilePath name <.> "elm"
              exists <- if Module.toChars name `elem` ["Vector", "Bitwise64"] then File.exists path else return False
              if not exists
                then return Nothing
                else
                  do  bytes <- File.readUtf8 path
                      result <- Timings.timedIO "module: parse" (\_ -> Parse.fromByteString Parse.Application bytes)
                      case result of
                        Right modul@(Src.Module (Just (A.At _ actualName)) _ _ imports _ _ _ _ _) | name == actualName ->
                          do  deps <- crawlImports foreignDeps mvar pkg src imports
                              return (Just (SOverlay docsStatus deps modul))

                        _ ->
                          return Nothing


crawlFile :: Map.Map Module.Name ForeignInterface -> Cell.Cell StatusDict -> Pkg.Name -> FilePath -> DocsStatus -> Module.Name -> FilePath -> IO (Maybe Status)
crawlFile foreignDeps mvar pkg src docsStatus expectedName path =
  do  bytes <- File.readUtf8 path
      result <- Timings.timedIO "module: parse" (\_ -> Parse.fromByteString (Parse.Package pkg) bytes)
      case result of
        Right modul@(Src.Module (Just (A.At _ actualName)) _ _ imports _ _ _ _ _) | expectedName == actualName ->
          do  deps <- crawlImports foreignDeps mvar pkg src imports
              return (Just (SLocal docsStatus deps modul))

        Left err ->
          return (noteSurrogate bytes err)

        _ ->
          return Nothing


-- ERR-1: decision L9 (a surrogate in a string literal is an error in a build to C) inside a dependency. Elm's report of a package
-- that does not build names neither the module nor the error, so the error of such a module is kept for that report.
noteSurrogate :: BS.ByteString -> Syntax.Error -> Maybe Status
noteSurrogate bytes err =
  let
    report = Syntax.toReport (Code.toSource bytes) err
  in
  if Flags.firmianaChecks () && "This is a surrogate, not a character" `List.isInfixOf` RDoc.toString (Report._message report)
    then Just (SSurrogate report)
    else Nothing


-- | the report of a package that did not build: the surrogate error of its first module (by name), else Elm's report
badBuild :: [(Module.Name, Report.Report)] -> Pkg.Name -> V.Version -> Fingerprint -> Exit.DetailsBadDep
badBuild surrogates pkg vsn f =
  case surrogates of
    (name, report) : _ -> Exit.BD_Surrogate pkg vsn name report
    [] -> Exit.BD_BadBuild pkg vsn f


crawlImports :: Map.Map Module.Name ForeignInterface -> Cell.Cell StatusDict -> Pkg.Name -> FilePath -> [Src.Import] -> IO (Map.Map Module.Name ())
crawlImports foreignDeps mvar pkg src imports =
  do  statusDict <- Cell.take mvar
      let deps = Map.fromList (map (\i -> (Src.getImportName i, ())) imports)
      let news = Map.difference deps statusDict
      mvars <- Fork.forkWithKey Module.toContext (crawlModule foreignDeps mvar pkg src DocsNotNeeded) news
      Cell.put mvar (Map.union mvars statusDict)
      mapM_ Fork.await mvars
      return deps


crawlKernel :: Map.Map Module.Name ForeignInterface -> Cell.Cell StatusDict -> Pkg.Name -> FilePath -> Module.Name -> IO (Maybe Status)
crawlKernel foreignDeps mvar pkg src name =
  do  let path = src </> Module.toFilePath name <.> "js"
      exists <- File.exists path
      if exists
        then
          do  bytes <- File.readUtf8 path
              result <- Kernel.fromByteString pkg (Map.mapMaybe getDepHome foreignDeps) bytes
              case result of
                Nothing ->
                  return Nothing

                Just (Kernel.Content imports chunks) ->
                  do  _ <- crawlImports foreignDeps mvar pkg src imports
                      return (Just (SKernelLocal chunks))
        else
          return (Just SKernelForeign)


getDepHome :: ForeignInterface -> Maybe Pkg.Name
getDepHome fi =
  case fi of
    ForeignSpecific (I.Interface pkg _ _ _ _) -> Just pkg
    ForeignAmbiguous                          -> Nothing



-- COMPILE


data Result
  = RLocal !I.Interface !Opt.LocalGraph (Maybe Docs.Module)
  | RForeign I.Interface
  | RKernelLocal [Kernel.Chunk]
  | RKernelForeign


compile :: Maybe (File.Writer R.PACKAGES, R.Stuff) -> Pkg.Name -> Cell.Cell (Map.Map Module.Name (Fork.SafeMVar (Maybe Result))) -> Module.Name -> Status -> IO (Maybe Result)
compile =
  compileIn Mode.elm


-- Firmiana (fix/elm-mode): a module of the overlay is Firmiana code (Canonicalize.Mode: built-in `List.List`); a module of a package is
-- Elm code
compileIn :: Mode.Mode -> Maybe (File.Writer R.PACKAGES, R.Stuff) -> Pkg.Name -> Cell.Cell (Map.Map Module.Name (Fork.SafeMVar (Maybe Result))) -> Module.Name -> Status -> IO (Maybe Result)
compileIn mode typed pkg mvar name status =
  case status of
    SOverlay docsStatus deps modul ->
      compileIn (Mode.Mode True False False) typed Pkg.dummyName mvar name (SLocal docsStatus deps modul)

    SLocal docsStatus deps modul ->
      do  resultsDict <- Cell.read mvar
          maybeResults <- traverse Fork.await (Map.intersection resultsDict deps)
          case sequence maybeResults of
            Nothing ->
              return Nothing

            Just results ->
              case typed of
                Nothing ->
                  -- Firmiana (JS-d3): a module of a package is elaborated for JavaScript as a project module is (an Elm module
                  -- gets exactly what `Compile.compile` gives: JsElab.needed is False without members); not an overlay
                  -- module (its kernels are the members).  `mode` (fix/elm-mode) is Firmiana for the overlay, Elm otherwise
                  case (if pkg == Pkg.dummyName then Compile.compileWith mode else Compile.compileJs mode) pkg (Map.mapMaybe getInterface results) modul of
                    Left _ ->
                      return Nothing

                    Right (Compile.Artifacts canonical annotations objects) ->
                      do  ifaces <- forceInterface (I.fromModule pkg canonical annotations)
                          docs <- makeDocs docsStatus canonical
                          return $ Just $ RLocal ifaces objects docs

                Just (writer, stuff) ->
                  case Compile.compileTypedWith mode pkg (Map.mapMaybe getInterface results) modul of
                    Left _ ->
                      return Nothing

                    Right (Compile.Artifacts canonical annotations objects, types) ->
                      do  TypesFile.write False writer (R.packageTypesFile stuff pkg name) name canonical types
                          ifaces <- forceInterface (I.fromModule pkg canonical annotations)
                          docs <- makeDocs docsStatus canonical
                          return $ Just $ RLocal ifaces objects docs

    SForeign iface ->
      return (Just (RForeign iface))

    SKernelLocal chunks ->
      return (Just (RKernelLocal chunks))

    SKernelForeign ->
      return (Just RKernelForeign)

    SSurrogate _ ->
      return Nothing        -- not reached: a package with such a module is not compiled


-- Firmiana: the interface of a module is evaluated in full by the thread that compiled the module, before the threads
-- of the modules that import it read it; several threads forcing one lazily built interface at once can deadlock
-- ("thread blocked indefinitely in an MVar operation": two of them block on thunks the other one has claimed)
forceInterface :: I.Interface -> IO I.Interface
forceInterface iface =
  do  _ <- Exception.evaluate (BL.length (BB.toLazyByteString (I.eInterface iface)))
      return iface


getInterface :: Result -> Maybe I.Interface
getInterface result =
  case result of
    RLocal iface _ _ -> Just iface
    RForeign iface   -> Just iface
    RKernelLocal _   -> Nothing
    RKernelForeign   -> Nothing



-- MAKE DOCS


data DocsStatus
  = DocsNeeded
  | DocsNotNeeded


getDocsStatus :: R.PackageCache -> Pkg.Name -> V.Version -> IO DocsStatus
getDocsStatus cache pkg vsn =
  do  exists <- File.exists (R.package cache pkg vsn </> "docs.json")
      if exists
        then return DocsNotNeeded
        else return DocsNeeded


makeDocs :: DocsStatus -> Can.Module -> IO (Maybe Docs.Module)
makeDocs status modul =
  case status of
    DocsNeeded ->
      do  result <- Docs.fromModule modul
          case result of
            Right docs -> return $ Just docs
            Left _     -> return $ Nothing

    DocsNotNeeded ->
      return Nothing


writeDocs :: File.Writer R.PACKAGES -> R.PackageCache -> Pkg.Name -> V.Version -> DocsStatus -> Map.Map Module.Name Result -> IO ()
writeDocs writer cache pkg vsn status results =
  case status of
    DocsNeeded ->
      JE.writeUgly writer (R.package cache pkg vsn </> "docs.json") $
        Docs.encode $ Map.mapMaybe toDocs results

    DocsNotNeeded ->
      return ()


toDocs :: Result -> Maybe Docs.Module
toDocs result =
  case result of
    RLocal _ _ docs -> docs
    RForeign _      -> Nothing
    RKernelLocal _  -> Nothing
    RKernelForeign  -> Nothing



-- DOWNLOAD PACKAGE


downloadPackage :: R.PackageCache -> Http.Manager -> Pkg.Name -> V.Version -> IO (Either Exit.PackageProblem ())
downloadPackage cache manager pkg vsn =
  do  offline <- Flags.getOffline     -- REG-R1b: `--offline` asks no server, here as in the solver
      if offline then return (Left Exit.PP_Offline) else downloadFromSite cache manager pkg vsn


downloadFromSite :: R.PackageCache -> Http.Manager -> Pkg.Name -> V.Version -> IO (Either Exit.PackageProblem ())
downloadFromSite cache manager pkg vsn =
  let
    url = Website.metadata pkg vsn "endpoint.json"
  in
  do  eitherByteString <-
        Http.get manager url [] id (return . Right)

      case eitherByteString of
        Left err ->
          return $ Left $ Exit.PP_BadEndpointRequest err

        Right byteString ->
          do  result <- JD.fromByteString endpointDecoder byteString
              case result of
                Left _ ->
                  return $ Left $ Exit.PP_BadEndpointContent url

                Right (endpoint, expectedHash) ->
                  Http.getArchive manager endpoint Exit.PP_BadArchiveRequest (Exit.PP_BadArchiveContent endpoint) $
                    \(sha, archive) ->
                      if expectedHash == Http.shaToChars sha
                      then Right <$> Http.writePackage (R.package cache pkg vsn) archive
                      else return $ Left $ Exit.PP_BadArchiveHash endpoint expectedHash (Http.shaToChars sha)


endpointDecoder :: JD.Decoder e (String, String)
endpointDecoder =
  do  url <- JD.field "url" JD.jsonString
      hash <- JD.field "hash" JD.jsonString
      return (Utf8.toChars url, Utf8.toChars hash)



-- BINARY


eDetails :: Details -> E.Builder
eDetails (Details t o i l f _) =
  File.eTime t
  <> eValidOutline o
  <> eBuildID i
  <> E.dict32 Module.eName eLocal l
  <> E.dict32 Module.eName eForeign f


dDetails :: D.Decoder Details
dDetails =
  do  t <- File.dTime
      o <- dValidOutline
      i <- dBuildID
      l <- D.dict32 Module.dName dLocal
      f <- D.dict32 Module.dName dForeign
      return (Details t o i l f ArtifactsCached)


eValidOutline :: ValidOutline -> E.Builder
eValidOutline outline =
  case outline of
    ValidApp s     -> E.u8  0 <> NE.eList32 Outline.ePath s
    ValidPkg p m d -> E.u8  1 <> Pkg.eName p <> E.list32 Module.eName m <> E.dict32 Pkg.eName V.eVersion d


dValidOutline :: D.Decoder ValidOutline
dValidOutline =
  do  tag <- D.u8
      case tag of
        0 -> liftM  ValidApp (NE.dList32 Outline.dPath)
        1 -> liftM3 ValidPkg Pkg.dName (D.list32 Module.dName) (D.dict32 Pkg.dName V.dVersion)
        _ -> D.expecting "ValidOutline"


eBuildID :: BuildID -> E.Builder
eBuildID (BuildID n) =
  E.u64 n


dBuildID :: D.Decoder BuildID
dBuildID =
  coerce D.u64


eLocal :: Local -> E.Builder
eLocal (Local p t d m i j) =
  E.chars64 p <> File.eTime t <> E.list32 Module.eName d <> E.bool m <> eBuildID i <> eBuildID j


dLocal :: D.Decoder Local
dLocal =
  do  p <- D.chars64
      t <- File.dTime
      d <- D.list32 Module.dName
      m <- D.bool
      i <- dBuildID
      j <- dBuildID
      return (Local p t d m i j)


eForeign :: Foreign -> E.Builder
eForeign (Foreign p ps) =
  Pkg.eName p <> E.list32 Pkg.eName ps


dForeign :: D.Decoder Foreign
dForeign =
  liftM2 Foreign Pkg.dName (D.list32 Pkg.dName)


eArtifacts :: Artifacts -> E.Builder
eArtifacts (Artifacts i o) =
  E.dict32 Module.eName I.eDependencyInterface i <> Opt.eGlobalGraph o


dArtifacts :: D.Decoder Artifacts
dArtifacts =
  liftM2 Artifacts (D.dict32 Module.dName I.dDependencyInterface) Opt.dGlobalGraph


eArtifactCache :: ArtifactCache -> E.Builder
eArtifactCache (ArtifactCache f a) =
  E.set32 (E.dict32 Pkg.eName V.eVersion) f <> eArtifacts a


dArtifactCache :: D.Decoder ArtifactCache
dArtifactCache =
  liftM2 ArtifactCache (D.set32 (D.dict32 Pkg.dName V.dVersion)) dArtifacts


