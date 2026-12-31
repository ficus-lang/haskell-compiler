{-# LANGUAGE BangPatterns, GADTs, PatternGuards, QuasiQuotes, TemplateHaskell, OverloadedStrings #-}
module Build
  ( fromExposed
  , fromPaths
  , fromRepl
  , Artifacts(..)
  , Root(..)
  , Module(..)
  , CachedInterface(..)
  , ReplArtifacts(..)
  , DocsGoal
  , keepDocs
  , writeDocs
  , ignoreDocs
  , getRootNames
  )
  where


import Prelude hiding (cycle)
import Data.Coerce (coerce)
import qualified Data.ByteString as B
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map.Utils as Map
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.NonEmptyList as NE
import qualified Data.OneOrMore as OneOrMore
import qualified Data.Set as Set
import qualified System.Directory as Dir
import qualified System.Environment as Environment
import qualified System.FilePath as FP
import System.FilePath ((</>), (<.>))

import qualified Crash
import qualified Graph
import qualified String as S
import qualified ThreadSafe.Cell as Cell
import qualified ThreadSafe.Fork as Fork

import qualified AST.Canonical as Can
import qualified AST.Source as Src
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Canonicalize.Environment.PreludeBits as PreludeBits
import qualified Canonicalize.Environment.PreludeVector as PreludeVector
import qualified Canonicalize.Mode as Mode
import qualified Compile
import qualified Elm.Details as Details
import qualified Elm.Docs as Docs
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Firmiana.ParserCompat as ParserCompat
import qualified Firmiana.ElmStrict as ElmStrict
import qualified Firmiana.FmnPackage as FmnPackage
import qualified Firmiana.BackendMark as BackendMark
import qualified Firmiana.CacheStamp as CacheStamp
import qualified Firmiana.IfaceMark as IfaceMark
import qualified Firmiana.Flags as Flags
import qualified Firmiana.IterOverlay as IterOverlay
import qualified File
import qualified Firmiana.TypesFile as TypesFile
import qualified Type.Readout as Typed
import qualified Json.Encode as E
import qualified Parse.Expect as Expect
import qualified Parse.Module as Parse
import qualified Reporting
import qualified Reporting.Annotation as A
import qualified Reporting.Error as Error
import qualified Reporting.Error.Docs as EDocs
import qualified Reporting.Error.Syntax as Syntax
import qualified Reporting.Error.Import as Import
import qualified Reporting.Exit as Exit
import qualified Reporting.Render.Type.Localizer as L
import qualified Root as R



-- ENVIRONMENT


data Env =
  Env
    { _key :: Reporting.BKey
    , _root :: R.Root
    , _stuff :: R.Stuff
    , _project :: Parse.ProjectType
    , _srcDirs :: [AbsoluteSrcDir]
    , _buildID :: Details.BuildID
    , _locals :: Map.Map Module.Name Details.Local
    , _foreigns :: Map.Map Module.Name Details.Foreign
    }


makeEnv :: Reporting.BKey -> R.Root -> R.Stuff -> Details.Details -> IO Env
makeEnv key root stuff (Details.Details _ validOutline buildID locals foreigns _) =
  case validOutline of
    Details.ValidApp givenSrcDirs ->
      do  srcDirs0 <- traverse (toAbsoluteSrcDir root) (NE.toList givenSrcDirs)
          extra <- Flags.getExtraSrcDir  -- Firmiana: the overlay module's directory
          let srcDirs = srcDirs0 ++ maybe [] (\d -> [AbsoluteSrcDir d]) extra
          return $ Env key root stuff Parse.Application srcDirs buildID locals foreigns

    Details.ValidPkg pkg _ _ ->
      do  srcDir@(AbsoluteSrcDir src) <- toAbsoluteSrcDir root (R.Relative "src")
          -- PKG-FMN: a package with a .fmn module has the overlay as an application does; an Elm package never sees it
          hasFmn <- FmnPackage.hasFmn src
          extra <- if hasFmn then Flags.getExtraSrcDir else return Nothing
          return $ Env key root stuff (Parse.Package pkg) (srcDir : maybe [] (\d -> [AbsoluteSrcDir d]) extra) buildID locals foreigns



-- SOURCE DIRECTORY


newtype AbsoluteSrcDir =
  AbsoluteSrcDir FilePath


toAbsoluteSrcDir :: R.Root -> R.Path -> IO AbsoluteSrcDir
toAbsoluteSrcDir root srcDir =
  AbsoluteSrcDir <$> Dir.canonicalizePath (R.toAbsolutePath root srcDir)


newtype AbsoluteElm =
  AbsoluteElm FilePath


toAbsoluteElm :: AbsoluteSrcDir -> FilePath -> AbsoluteElm
toAbsoluteElm (AbsoluteSrcDir srcDir) path =
  AbsoluteElm (srcDir </> path)



-- FROM EXPOSED


fromExposed :: File.Writer R.PROJECT -> Reporting.Style -> R.Root -> R.Stuff -> Details.Details -> DocsGoal docs -> NE.List Module.Name -> IO (Either Exit.BuildProblem docs)
fromExposed writer style root stuff details docsGoal exposed@(NE.List e es) =
  Reporting.trackBuild style $ \key ->
  do  env <- makeEnv key root stuff details
      typedOutput <- Flags.getTypedOutput
      if typedOutput then BackendMark.recordC stuff else return ()     -- Firmiana (JS-b)
      dmvar <- Details.loadInterfaces stuff details

      -- crawl
      mvar <- Cell.newEmpty
      let docsNeed = _goalNeed docsGoal
      roots <- Map.fromKeysA (\n -> Fork.fork (Module.toContext n) (crawlModule env mvar docsNeed n)) (e:es)
      Cell.put mvar roots
      mapM_ Fork.await roots
      statuses <- traverse Fork.await =<< Cell.read mvar

      -- compile
      midpoint <- checkMidpoint dmvar statuses
      case midpoint of
        Left problem ->
          return (Left (Exit.BuildProjectProblem problem))

        Right foreigns ->
          do  rmvar <- Cell.newEmpty
              resultMVars <- Fork.forkWithKey Module.toContext (checkModule writer env foreigns rmvar) statuses
              Cell.put rmvar resultMVars
              results <- traverse Fork.await resultMVars
              writeDetails writer stuff details results
              recordBackend typedOutput stuff results
              finalizeExposed writer root docsGoal exposed results



-- FROM PATHS


data Artifacts =
  Artifacts
    { _name :: Pkg.Name
    , _deps :: Dependencies
    , _roots :: NE.List Root
    , _modules :: [Module]
    }


data Module
  = Fresh Module.Name I.Interface Opt.LocalGraph
  | Cached Module.Name Bool (Cell.Cell CachedInterface)


type Dependencies =
  Map.Map ModuleName.Canonical I.DependencyInterface


fromPaths :: File.Writer R.PROJECT -> Reporting.Style -> R.Root -> R.Stuff -> Details.Details -> NE.List FilePath -> IO (Either Exit.BuildProblem Artifacts)
fromPaths writer style root stuff details paths =
  Reporting.trackBuild style $ \key ->
  do  env <- makeEnv key root stuff details
      typedOutput <- Flags.getTypedOutput
      if typedOutput then BackendMark.recordC stuff else return ()     -- Firmiana (JS-b)

      elroots <- findRoots env paths
      case elroots of
        Left problem ->
          return (Left (Exit.BuildProjectProblem problem))

        Right lroots ->
          do  -- crawl
              dmvar <- Details.loadInterfaces stuff details
              smvar <- Cell.new Map.empty
              srootMVars <- traverse (Fork.fork_ . crawlRoot env smvar) lroots
              sroots <- traverse Fork.await srootMVars
              statuses <- traverse Fork.await =<< Cell.read smvar

              midpoint <- checkMidpointAndRoots dmvar statuses sroots
              case midpoint of
                Left problem ->
                  return (Left (Exit.BuildProjectProblem problem))

                Right foreigns ->
                  do  -- compile
                      rmvar <- Cell.newEmpty
                      resultsMVars <- Fork.forkWithKey Module.toContext (checkModule writer env foreigns rmvar) statuses
                      Cell.put rmvar resultsMVars
                      rrootMVars <- traverse (Fork.fork_ . checkRoot writer env resultsMVars) sroots
                      results <- traverse Fork.await resultsMVars
                      writeDetails writer stuff details results
                      recordBackend typedOutput stuff results
                      toArtifacts env foreigns results <$> traverse Fork.await rrootMVars



-- GET ROOT NAMES


getRootNames :: Artifacts -> NE.List Module.Name
getRootNames (Artifacts _ _ roots _) =
  fmap getRootName roots


getRootName :: Root -> Module.Name
getRootName root =
  case root of
    Inside  name     -> name
    Outside name _ _ -> name



-- CRAWL


type StatusDict =
  Map.Map Module.Name (Fork.SafeMVar Status)


data Status
  = SCached Details.Local
  | SChanged Details.Local B.ByteString Src.Module DocsNeed
  | SBadImport Import.Problem
  | SBadSyntax FilePath File.Time B.ByteString Syntax.Error
  | SForeign Pkg.Name
  | SKernel


crawlDeps :: Env -> Cell.Cell StatusDict -> [Module.Name] -> a -> IO a
crawlDeps env mvar deps blockedValue =
  do  statusDict <- Cell.take mvar
      let depsDict = Map.fromKeys (\_ -> ()) deps
      let newsDict = Map.difference depsDict statusDict
      statuses <- Fork.forkWithKey Module.toContext crawlNew newsDict
      Cell.put mvar (Map.union statuses statusDict)
      mapM_ Fork.await statuses
      return blockedValue
  where
    crawlNew name () = crawlModule env mvar (DocsNeed False) name


crawlModule :: Env -> Cell.Cell StatusDict -> DocsNeed -> Module.Name -> IO Status
crawlModule env@(Env _ root stuff projectType srcDirs buildID locals foreigns) mvar docsNeed name =
  do  let baseName = Module.toFilePath name

      paths0 <- concat <$> traverse (\d -> map AbsoluteElm <$> File.existingModuleFiles (coerce (toAbsoluteElm d baseName))) srcDirs

      -- Firmiana (module rule, V2): a module that Firmiana adds to the core library (the overlay directory: Vector, Bitwise64, ...) yields to
      -- a module of the project and to a module of a package of the same name, so that Elm's "ambiguous module" error does not appear
      -- in builds to C for a program that has its own `Vector`
      extraDir <- Flags.getExtraSrcDir
      let inOverlay (AbsoluteElm p) = maybe False (\d -> FP.addTrailingPathSeparator d `List.isPrefixOf` p) extraDir
          (overlayPaths, otherPaths) = List.partition inOverlay paths0
          paths =
            if not (null otherPaths) || Map.member name foreigns then otherPaths else overlayPaths

      case paths of
        [elm@(AbsoluteElm path)] ->
          case Map.lookup name foreigns of
            Just (Details.Foreign dep deps) ->
              return $ SBadImport $ Import.Ambiguous path [] dep deps

            Nothing ->
              do  newTime <- File.getTime path
                  typedOutput <- Flags.getTypedOutput
                  -- Firmiana (JS-b): objects written by a build to C are stale for a build to JavaScript (Firmiana.BackendMark)
                  cObjects <- if typedOutput then return False else BackendMark.jsStale stuff
                  case Map.lookup name locals of
                    Nothing ->
                      crawlFile env mvar docsNeed name elm newTime buildID

                    Just local@(Details.Local oldPath oldTime deps _ lastChange _) ->
                      if path /= oldPath || oldTime /= newTime || needsDocs docsNeed || typedOutput || cObjects
                      then crawlFile env mvar docsNeed name elm newTime lastChange
                      else crawlDeps env mvar deps (SCached local)

        p1:p2:ps ->
          return $ SBadImport $
            Import.AmbiguousLocal
              (R.toRelativePath root (coerce p1))
              (R.toRelativePath root (coerce p2))
              (map (R.toRelativePath root) (coerce ps))

        [] ->
          case Map.lookup name foreigns of
            Just (Details.Foreign dep deps) ->
              case deps of
                [] ->
                  return $ SForeign dep

                d:ds ->
                  return $ SBadImport $ Import.AmbiguousForeign dep d ds

            Nothing ->
              if Module.isKernel name && Parse.isKernel projectType then
                do  exists <- File.exists ("src" </> Module.toFilePath name <.> "js")
                    return $ if exists then SKernel else SBadImport Import.NotFound
              else
                return $ SBadImport Import.NotFound


-- Firmiana (H21b, module rule): the sorts of the overlay (FmnOverlaySort) are written on the overlay's `Vector`. When a package of the program
-- exposes a module named `Vector`, that module wins over the overlay's (see `crawlModule`) and the sorts would import it: then the list
-- variant that `writeOverlay` (Make.hs) writes beside it is read instead (a `Vector` of the project itself is found by `writeOverlay`)
sortOverlaySource :: Map.Map Module.Name Details.Foreign -> FilePath -> Module.Name -> B.ByteString -> IO B.ByteString
sortOverlaySource foreigns path name source =
  do  extra <- Flags.getExtraSrcDir
      let inOverlay = maybe False (\d -> FP.addTrailingPathSeparator d `List.isPrefixOf` path) extra
      let variant =
            case Module.toChars name of
              "FmnOverlaySort" -> Just "FmnOverlaySort.list.txt"
              "Iter" -> Just IterOverlay.iterNoVectorFileName     -- ITER-a: without the Vector conversions
              _ -> Nothing
      case variant of
        Just file | inOverlay && any ((== "Vector") . Module.toChars) (Map.keys foreigns) ->
          File.readUtf8 (FP.replaceFileName path file)
        _ ->
          return source


-- Firmiana: what a module is parsed as. The overlay modules that may hold what only a kernel package may are parsed as a module of a
-- kernel package: Concurrent (T1a-2, an effect module, Firmiana.Mono.Concurrent) and Bits (BITOPS, its `infix` declarations); the
-- others as a module of an application, in a package too (PKG-FMN)
parsedAs :: FilePath -> Parse.ProjectType -> IO Parse.ProjectType
parsedAs path projectType =
  do  inOverlay <- isOverlayPath path
      return $
        if not inOverlay then projectType
        else if FP.takeFileName path `elem` ["Concurrent.elm", "Bits.elm"] then Parse.Package Pkg.kernel
        else Parse.Application


-- | Firmiana (COMPAT-FIX1): the files of one module name without the overlay's, when the project has one of that name
preferProjectFiles :: [FilePath] -> IO [FilePath]
preferProjectFiles files =
  do  inOverlay <- mapM isOverlayPath files
      let other = [ f | (f, False) <- zip files inOverlay ]
      return (if null other then files else other)


-- | Firmiana: a module of the overlay directory (Flags.getExtraSrcDir: elm-stuff/firmiana-overlay or firmiana-overlay-js)
isOverlayPath :: FilePath -> IO Bool
isOverlayPath path =
  do  extra <- Flags.getExtraSrcDir
      return (maybe False (\d -> FP.addTrailingPathSeparator d `List.isPrefixOf` path) extra)


crawlFile :: Env -> Cell.Cell StatusDict -> DocsNeed -> Module.Name -> AbsoluteElm -> File.Time -> Details.BuildID -> IO Status
crawlFile env@(Env _ _ _ projectType _ buildID _ foreigns) mvar docsNeed expectedName (AbsoluteElm path) time lastChange =
  do  source0 <- File.readUtf8 path
      source <- sortOverlaySource foreigns path expectedName source0
      -- Firmiana T1a-2: the overlay's `Concurrent` is an effect module of the core library: parsed as a module of a kernel package;
      -- (BITOPS) the overlay's `Bits` too, for its `infix` declarations
      result <- parseFor path projectType source
      case result of
        Left err ->
          return $ SBadSyntax path time source err

        Right modul@(Src.Module maybeActualName _ _ imports values _ _ _ _) ->
          case maybeActualName of
            Nothing ->
              return $ SBadSyntax path time source (Syntax.ModuleNameUnspecified expectedName)

            Just name@(A.At _ actualName) ->
              if expectedName == actualName then
                let
                  deps = map Src.getImportName imports
                  local = Details.Local path time deps (any isMain values) lastChange buildID
                in
                crawlDeps env mvar deps (SChanged local source modul docsNeed)
              else
                return $ SBadSyntax path time source (Syntax.ModuleNameMismatch expectedName name)


isMain :: A.Located Src.Value -> Bool
isMain (A.At _ (Src.Value (A.At _ name) _ _ _)) =
  name == N.main



-- CHECK MODULE


type ResultDict =
  Map.Map Module.Name (Fork.SafeMVar Result)


data Result
  = RNew !Details.Local !I.Interface !Opt.LocalGraph !(Maybe Docs.Module)
  | RSame !Details.Local !I.Interface !Opt.LocalGraph !(Maybe Docs.Module)
  | RCached Bool Details.BuildID (Cell.Cell CachedInterface)
  | RNotFound Import.Problem
  | RProblem Error.Module
  | RBlocked
  | RForeign I.Interface
  | RKernel


data CachedInterface
  = Unneeded
  | Loaded I.Interface
  | Corrupted


checkModule :: File.Writer R.PROJECT -> Env -> Dependencies -> Cell.Cell ResultDict -> Module.Name -> Status -> IO Result
checkModule writer env@(Env _ _ stuff projectType _ _ _ _) foreigns resultsMVar name status =
  case status of
    SCached local@(Details.Local path time deps hasMain lastChange lastCompile) ->
      do  results <- Cell.read resultsMVar
          depsStatus <- checkDeps stuff results deps lastCompile
          case depsStatus of
            DepsChange ifaces ->
              do  source <- File.readUtf8 path
                  result <- parseFor path projectType source
                  case result of
                    Right modul -> compile writer env (DocsNeed False) local source ifaces modul
                    Left err ->
                      return $ RProblem $
                        Error.Module name path time source (Error.BadSyntax err)

            DepsSame _ _ ->
              do  mvar <- Cell.new Unneeded
                  return (RCached hasMain lastChange mvar)

            DepsBlock ->
              return RBlocked

            DepsNotFound problems ->
              do  source <- File.readUtf8 path
                  result <- parseFor path projectType source
                  return $ RProblem $ Error.Module name path time source $
                    case result of
                      Right (Src.Module _ _ _ imports _ _ _ _ _) ->
                         Error.BadImports (toImportErrors env results imports problems)

                      Left err ->
                        Error.BadSyntax err

    SChanged local@(Details.Local path time deps _ _ lastCompile) source modul@(Src.Module _ _ _ imports _ _ _ _ _) docsNeed ->
      do  results <- Cell.read resultsMVar
          hidden <- hiddenImports env path imports      -- Firmiana (L42; fix/elm-strict)
          depsStatus <- if null hidden then checkDeps stuff results deps lastCompile else return DepsBlock
          case hidden of
           h : hs ->
            do  (env', results') <- withoutHidden env results (map fst (h : hs))
                return $ RProblem $ Error.Module name path time source $
                  Error.BadImports (toImportErrors env' results' imports (NE.List h hs))
           [] ->
            case depsStatus of
              DepsChange ifaces ->
                compile writer env docsNeed local source ifaces modul

              DepsSame same cached ->
                do  maybeLoaded <- loadInterfaces stuff same cached
                    case maybeLoaded of
                      Nothing     -> return RBlocked
                      Just ifaces -> compile writer env docsNeed local source ifaces modul

              DepsBlock ->
                return RBlocked

              DepsNotFound problems ->
                return $ RProblem $ Error.Module name path time source $
                  Error.BadImports (toImportErrors env results imports problems)

    SBadImport importProblem ->
      return (RNotFound importProblem)

    SBadSyntax path time source err ->
      return $ RProblem $ Error.Module name path time source $
        Error.BadSyntax err

    SForeign home ->
      case $(Map.require 'checkModule) (ModuleName.Canonical home name) foreigns (Module.toChars . ModuleName._module) of
        I.Public iface  -> return (RForeign iface)
        I.Private _ _ _ -> $(Crash.crash 'checkModule) $ "mistakenly seeing private interface for " ++ Pkg.toChars home ++ " " ++ Module.toChars name

    SKernel ->
      return RKernel



-- CHECK DEPS


data DepsStatus
  = DepsChange (Map.Map Module.Name I.Interface)
  | DepsSame [Dep] [CDep]
  | DepsBlock
  | DepsNotFound (NE.List (Module.Name, Import.Problem))


checkDeps :: R.Stuff -> ResultDict -> [Module.Name] -> Details.BuildID -> IO DepsStatus
checkDeps stuff results deps lastCompile =
  checkDepsHelp stuff results deps [] [] [] [] False Details.zero lastCompile


type Dep = (Module.Name, I.Interface)
type CDep = (Module.Name, Cell.Cell CachedInterface)


checkDepsHelp :: R.Stuff -> ResultDict -> [Module.Name] -> [Dep] -> [Dep] -> [CDep] -> [(Module.Name,Import.Problem)] -> Bool -> Details.BuildID -> Details.BuildID -> IO DepsStatus
checkDepsHelp stuff results deps new same cached importProblems isBlocked lastDepChange lastCompile =
  case deps of
    dep:otherDeps ->
      do  result <- Fork.await $ $(Map.require 'checkDepsHelp) dep results Module.toChars
          case result of
            RNew (Details.Local _ _ _ _ lastChange _) iface _ _ ->
              checkDepsHelp stuff results otherDeps ((dep,iface) : new) same cached importProblems isBlocked (max lastChange lastDepChange) lastCompile

            RSame (Details.Local _ _ _ _ lastChange _) iface _ _ ->
              checkDepsHelp stuff results otherDeps new ((dep,iface) : same) cached importProblems isBlocked (max lastChange lastDepChange) lastCompile

            RCached _ lastChange mvar ->
              checkDepsHelp stuff results otherDeps new same ((dep,mvar) : cached) importProblems isBlocked (max lastChange lastDepChange) lastCompile

            RNotFound prob ->
              checkDepsHelp stuff results otherDeps new same cached ((dep,prob) : importProblems) True lastDepChange lastCompile

            RProblem _ ->
              checkDepsHelp stuff results otherDeps new same cached importProblems True lastDepChange lastCompile

            RBlocked ->
              checkDepsHelp stuff results otherDeps new same cached importProblems True lastDepChange lastCompile

            RForeign iface ->
              checkDepsHelp stuff results otherDeps new ((dep,iface) : same) cached importProblems isBlocked lastDepChange lastCompile

            RKernel ->
              checkDepsHelp stuff results otherDeps new same cached importProblems isBlocked lastDepChange lastCompile


    [] ->
      case reverse importProblems of
        p:ps ->
          return $ DepsNotFound (NE.List p ps)

        [] ->
          if isBlocked then
            return $ DepsBlock

          else if null new && lastDepChange <= lastCompile then
            return $ DepsSame same cached

          else
            do  maybeLoaded <- loadInterfaces stuff same cached
                case maybeLoaded of
                  Nothing     -> return DepsBlock
                  Just ifaces -> return $ DepsChange $ Map.union (Map.fromList new) ifaces



-- Firmiana (L42): the imports of a program module that name a module of a package which is importable only because an overlay
-- module needs it (Elm.Details.verifyApp, Flags.getOverlayOnlyPkgs): for the program they are not found, as in Elm, with Elm's
-- message. A module in the overlay directory may import them.
overlayOnlyImports :: Env -> FilePath -> [Src.Import] -> IO [(Module.Name, Import.Problem)]
overlayOnlyImports (Env _ _ _ _ _ _ _ foreigns) path imports =
  do  pkgs <- Flags.getOverlayOnlyPkgs
      extra <- Flags.getExtraSrcDir
      let inOverlay = maybe False (\d -> FP.addTrailingPathSeparator d `List.isPrefixOf` path) extra
      let named = [ (n, dep) | n <- map Src.getImportName imports, Just (Details.Foreign dep _) <- [Map.lookup n foreigns] ]
      hidden <- mapM (\(n, dep) -> ParserCompat.hidden dep n) named          -- COMPAT-a C1
      return
        [ (n, Import.NotFound)
        | not inOverlay
        , ((n, dep), only) <- zip named hidden
        , only || Pkg.toChars dep `elem` pkgs
        ]


-- Firmiana (fix/elm-strict): the imports that Elm would not find: those of L42 and (Firmiana.ElmStrict) those of a .elm module that only
-- the overlay answers, in the order of the imports
hiddenImports :: Env -> FilePath -> [Src.Import] -> IO [(Module.Name, Import.Problem)]
hiddenImports env path imports =
  do  l42 <- overlayOnlyImports env path imports
      fmn <- isFmnCode path
      strict <- ElmStrict.overlayImports (onlyOverlay env) (ElmStrict.isElmModule fmn) imports
      let order = map Src.getImportName imports
          position (n, _) = List.elemIndex n order
      return (List.sortOn position (List.nubBy (\a b -> fst a == fst b) (l42 ++ strict)))


-- | Firmiana (fix/elm-strict): a module name that only a module of the overlay answers (no module of the project's source
-- directories, no module of a package)
onlyOverlay :: Env -> Module.Name -> IO Bool
onlyOverlay (Env _ _ _ _ srcDirs _ _ foreigns) name =
  if Map.member name foreigns then return False else
  do  extra <- Flags.getExtraSrcDir
      case extra of
        Nothing -> return False
        Just dir ->
          do  let inOverlay p = FP.addTrailingPathSeparator dir `List.isPrefixOf` p
              paths <- concat <$> traverse (\d -> File.existingModuleFiles (coerce (toAbsoluteElm d (Module.toFilePath name)))) srcDirs
              let (overlay, own) = List.partition inOverlay paths
              return (null own && not (null overlay))


-- the environment and results as Elm sees them (for the suggestions of the message): without the modules of the overlay-only
-- packages (L42) nor the modules of the overlay (fix/elm-strict)
withoutHidden :: Env -> ResultDict -> [Module.Name] -> IO (Env, ResultDict)
withoutHidden env results names =
  do  let (env1, results1) = withoutOverlayOnly env results names
      gone <- ElmStrict.overlayNames (onlyOverlay env1) (Map.keys results1 ++ Map.keys (_locals env1))
      let goneSet = Set.fromList gone
      return ( env1 { _locals = Map.withoutKeys (_locals env1) goneSet }, Map.withoutKeys results1 goneSet )


-- the environment and results as Elm sees them: without the modules of the overlay-only packages (for the suggestions of the message)
withoutOverlayOnly :: Env -> ResultDict -> [Module.Name] -> (Env, ResultDict)
withoutOverlayOnly env@(Env _ _ _ _ _ _ _ foreigns) results names =
  let
    pkgs = [ dep | n <- names, Just (Details.Foreign dep _) <- [Map.lookup n foreigns] ]
    gone = Map.keysSet (Map.filter (\(Details.Foreign dep _) -> dep `elem` pkgs) foreigns)
  in
  ( env { _foreigns = Map.withoutKeys foreigns gone }, Map.withoutKeys results gone )



-- TO IMPORT ERROR


toImportErrors :: Env -> ResultDict -> [Src.Import] -> NE.List (Module.Name, Import.Problem) -> NE.List Import.Error
toImportErrors (Env _ _ _ _ _ _ locals foreigns) results imports problems =
  let
    knownModules =
      Set.unions
        [ Map.keysSet foreigns
        , Map.keysSet locals
        , Map.keysSet results
        ]

    unimportedModules =
      Set.difference knownModules (Set.fromList (map Src.getImportName imports))

    regionDict =
      Map.fromList (map (\(Src.Import (A.At region name) _ _) -> (name, region)) imports)

    toError (name, problem) =
      Import.Error ($(Map.require 'toImportErrors) name regionDict Module.toChars) name unimportedModules problem
  in
  fmap toError problems



-- LOAD CACHED INTERFACES


loadInterfaces :: R.Stuff -> [Dep] -> [CDep] -> IO (Maybe (Map.Map Module.Name I.Interface))
loadInterfaces stuff same cached =
  do  loading <- traverse (\(n,v) -> Fork.fork (Module.toContext n) (loadInterface stuff n v)) cached
      maybeLoaded <- traverse Fork.await loading
      case sequence maybeLoaded of
        Nothing ->
          return Nothing

        Just loaded ->
          return $ Just $ Map.union (Map.fromList loaded) (Map.fromList same)


loadInterface :: R.Stuff -> Module.Name -> Cell.Cell CachedInterface -> IO (Maybe Dep)
loadInterface stuff name ciMvar =
  do  cachedInterface <- Cell.take ciMvar
      case cachedInterface of
        Corrupted ->
          do  Cell.put ciMvar cachedInterface
              return Nothing

        Loaded iface ->
          do  Cell.put ciMvar cachedInterface
              return (Just (name, iface))

        Unneeded ->
          do  maybeIface <- File.readBytes I.dInterface (R.elmi stuff name)
              case maybeIface of
                Nothing ->
                  do  Cell.put ciMvar Corrupted
                      return Nothing

                Just iface ->
                  do  Cell.put ciMvar (Loaded iface)
                      return (Just (name, iface))



-- CHECK PROJECT


checkMidpoint :: Fork.SafeMVar (Maybe Dependencies) -> Map.Map Module.Name Status -> IO (Either Exit.BuildProjectProblem Dependencies)
checkMidpoint dmvar statuses =
  case checkForCycles statuses of
    Nothing ->
      do  maybeForeigns <- Fork.await dmvar
          case maybeForeigns of
            Nothing -> return (Left Exit.BP_CannotLoadDependencies)
            Just fs -> return (Right fs)

    Just cycle ->
      do  _ <- Fork.await dmvar
          return (Left (Exit.BP_Cycle cycle))


checkMidpointAndRoots :: Fork.SafeMVar (Maybe Dependencies) -> Map.Map Module.Name Status -> NE.List RootStatus -> IO (Either Exit.BuildProjectProblem Dependencies)
checkMidpointAndRoots dmvar statuses sroots =
  case checkForCycles statuses of
    Nothing ->
      case checkUniqueRoots statuses sroots of
        Nothing ->
          do  maybeForeigns <- Fork.await dmvar
              case maybeForeigns of
                Nothing -> return (Left Exit.BP_CannotLoadDependencies)
                Just fs -> return (Right fs)

        Just problem ->
          do  _ <- Fork.await dmvar
              return (Left problem)

    Just cycle ->
      do  _ <- Fork.await dmvar
          return (Left (Exit.BP_Cycle cycle))



-- CHECK FOR CYCLES


checkForCycles :: Map.Map Module.Name Status -> Maybe (Graph.MinimalCycle Module.Name)
checkForCycles modules =
  checkForCyclesHelp $ Graph.toSCC $ Map.foldrWithKey addToGraph [] modules


checkForCyclesHelp :: [Graph.SCC Module.Name ()] -> Maybe (Graph.MinimalCycle Module.Name)
checkForCyclesHelp sccs =
  case sccs of
    [] ->
      Nothing

    scc:otherSccs ->
      case scc of
        Graph.Acyclic _ -> checkForCyclesHelp otherSccs
        Graph.Cyclic  c ->
          Graph.withMinimalCycle selector c Graph._key $ \() cycle ->
            Just cycle
  where
    selector = Graph.RootSelector $ \node _ -> (Graph._key node, ())


addToGraph :: Module.Name -> Status -> [Graph.Node Module.Name ()] -> [Graph.Node Module.Name ()]
addToGraph name status graph =
    Graph.Node name () dependencies : graph
  where
    dependencies =
      case status of
        SCached  (Details.Local _ _ deps _ _ _)       -> deps
        SChanged (Details.Local _ _ deps _ _ _) _ _ _ -> deps
        SBadImport _                                  -> []
        SBadSyntax _ _ _ _                            -> []
        SForeign _                                    -> []
        SKernel                                       -> []



-- CHECK UNIQUE ROOTS


checkUniqueRoots :: Map.Map Module.Name Status -> NE.List RootStatus -> Maybe Exit.BuildProjectProblem
checkUniqueRoots insides sroots =
  let
    outsidesDict =
      Map.fromListWith OneOrMore.more (Maybe.mapMaybe rootStatusToNamePathPair (NE.toList sroots))
  in
  case Map.traverseWithKey checkOutside outsidesDict of
    Left problem ->
      Just problem

    Right outsides ->
      case sequence_ (Map.intersectionWithKey checkInside outsides insides) of
        Right ()     -> Nothing
        Left problem -> Just problem


rootStatusToNamePathPair :: RootStatus -> Maybe (Module.Name, OneOrMore.OneOrMore FilePath)
rootStatusToNamePathPair sroot =
  case sroot of
    SInside _                                         -> Nothing
    SOutsideOk (Details.Local path _ _ _ _ _) _ modul -> Just (Src.getName modul, OneOrMore.one path)
    SOutsideErr _                                     -> Nothing


checkOutside :: Module.Name -> OneOrMore.OneOrMore FilePath -> Either Exit.BuildProjectProblem FilePath
checkOutside name paths =
  case OneOrMore.destruct NE.List paths of
    NE.List p  []     -> Right p
    NE.List p1 (p2:_) -> Left (Exit.BP_RootNameDuplicate name p1 p2)


checkInside :: Module.Name -> FilePath -> Status -> Either Exit.BuildProjectProblem ()
checkInside name p1 status =
  case status of
    SCached  (Details.Local p2 _ _ _ _ _)       -> Left (Exit.BP_RootNameDuplicate name p1 p2)
    SChanged (Details.Local p2 _ _ _ _ _) _ _ _ -> Left (Exit.BP_RootNameDuplicate name p1 p2)
    SBadImport _                                -> Right ()
    SBadSyntax _ _ _ _                          -> Right ()
    SForeign _                                  -> Right ()
    SKernel                                     -> Right ()



-- COMPILE MODULE


-- | Firmiana: the one check that tells a `.fmn` module from a `.elm` one; it gives Parse.Module its `fmn` flag (FFI-a1: `extern`)
-- and Canonicalize its mode (fix/elm-mode: Canonicalize.Mode)
isFmnPath :: FilePath -> Bool
isFmnPath path =
  FP.takeExtension path == ".fmn"


-- | Firmiana (fix/elm-mode): the mode of Canonicalize: a `.fmn` module, or a module of the overlay (Firmiana code in `.elm` files, which
-- uses the built-in `List.List`); every other `.elm` module follows Elm 0.19.3
isFmnCode :: FilePath -> IO Bool
isFmnCode path =
  if isFmnPath path then return True else isOverlayPath path


-- | Firmiana (fix/elm-strict): parse a module of the project: `extern` in a .fmn file, the Elm mode (Firmiana.ElmStrict) in a .elm
-- module that is not one of the overlay
parseFor :: FilePath -> Parse.ProjectType -> B.ByteString -> IO (Either Syntax.Error Src.Module)
parseFor path givenType source =
  do  fmn <- isFmnCode path
      projectType <- parsedAs path givenType
      -- EXPECT-1: a build of `fmn test` reads some pragmas that are not well formed as white space (Parse.Expect.repair)
      testing <- Environment.lookupEnv Expect.variable
      let written = if maybe False (not . null) testing then Expect.repair source else source
      result <- ElmStrict.parse (isFmnPath path) (ElmStrict.isElmModule fmn) projectType written
      -- Ficcus (PRELUDE-1): the soft prelude import of the built-in `Vector` in a `.fmn` module (Canonicalize.Environment.PreludeVector)
      -- (BITOPS) and the one of the bitwise operators (Canonicalize.Environment.PreludeBits)
      let parsed = if isFmnPath path then fmap (PreludeBits.addSoftImport source . PreludeVector.addSoftImport source) result else result
      -- EXPECT-1: in a build of `fmn test`, the functions of the module's EXPECT pragmas (Parse.Expect)
      case (testing, parsed) of
        (Just (_ : _), Right modul) -> Expect.inject (isFmnPath path) (ElmStrict.isElmModule fmn) source modul
        _ -> return parsed


compile :: File.Writer R.PROJECT -> Env -> DocsNeed -> Details.Local -> B.ByteString -> Map.Map Module.Name I.Interface -> Src.Module -> IO Result
compile writer (Env key _ stuff projectType _ buildID _ _) docsNeed (Details.Local path time deps main lastChange _) source ifaces modul =
  do  inOverlay <- isOverlayPath path
      -- PKG-FMN: in a package too, a module of the overlay is one of `author/project`, whose names the back ends know
      let pkg = if inOverlay then Pkg.dummyName else projectTypeToPkg projectType
      typedOutput <- Flags.getTypedOutput
      -- Firmiana (fix/elm-mode): Firmiana-only rules hold in a `.fmn` module; (E3c) one of a build to C (typed output) may have
      -- ports of the Firmiana payload types, (JS-b) a `.fmn` module of a build to JavaScript ports of `Word64`
      fmn <- isFmnCode path
      let mode = Mode.Mode fmn (typedOutput && fmn) (not typedOutput && isFmnPath path)
      let compile_ m =
            if typedOutput
              then fmap (\(a, t) -> (a, Just t)) (Compile.compileTypedWith mode pkg ifaces m)
              else fmap (\a -> (a, Nothing)) (Compile.compileJs mode pkg ifaces m)     -- Firmiana (JS-d1)
      testing <- Environment.lookupEnv Expect.variable
      -- EXPECT-1: the errors of a module with expectations are those of the expressions as written (Parse.Expect.checkOnly)
      let first = compile_ modul
      compiled <-
        case (first, testing) of
          (Left _, Just (_ : _)) | Expect.hasExpectations source ->
            do  checked <- Expect.checkOnly (isFmnPath path) (ElmStrict.isElmModule fmn) source modul
                return $ case checked of
                  Right plain -> case compile_ plain of
                    Left errors -> Left errors
                    Right _ -> first
                  Left _ -> first
          _ -> return first
      compileHelp writer key stuff pkg path time deps main lastChange buildID docsNeed source modul compiled


compileHelp :: File.Writer R.PROJECT -> Reporting.BKey -> R.Stuff -> Pkg.Name -> FilePath -> File.Time -> [Module.Name] -> Bool -> Details.BuildID -> Details.BuildID -> DocsNeed -> B.ByteString -> Src.Module -> Either Error.Error (Compile.Artifacts, Maybe Typed.Typed) -> IO Result
compileHelp writer key stuff pkg path time deps main lastChange buildID docsNeed source modul compiled =
  case compiled of
    Right (Compile.Artifacts canonical annotations objects, maybeTyped) ->
      do  result <- makeDocs docsNeed canonical
          case result of
            Left err ->
              return $ RProblem $
                Error.Module (Src.getName modul) path time source (Error.BadDocs err)

            Right docs ->
              do  let name = Src.getName modul
                  let iface = I.fromModule pkg canonical annotations
                  let elmi = R.elmi stuff name
                  CacheStamp.writeWhole writer (R.elmo stuff name) Opt.eLocalGraph objects
                  mapM_ (writeTypes writer stuff name canonical) maybeTyped
                  maybeOldi <- File.readBytes I.dInterface elmi
                  case maybeOldi of
                    Just oldi | oldi == iface ->
                      do  -- iface should be fully forced by equality check
                          Reporting.report key Reporting.BDone
                          let local = Details.Local path time deps main lastChange buildID
                          return (RSame local iface objects docs)

                    _ ->
                      do  -- iface may be lazy still
                          IfaceMark.record writer stuff (Details.buildNumber buildID)     -- Firmiana (#2368)
                          CacheStamp.writeWhole writer elmi I.eInterface iface
                          Reporting.report key Reporting.BDone
                          let local = Details.Local path time deps main buildID buildID
                          return (RNew local iface objects docs)

    Left err ->
      return $ RProblem $
        Error.Module (Src.getName modul) path time source err


-- Firmiana: the `.types` dump of one module, written next to its .elmo
writeTypes :: File.Writer R.PROJECT -> R.Stuff -> Module.Name -> Can.Module -> Typed.Typed -> IO ()
writeTypes writer stuff name canonical typed =
  TypesFile.write True writer (R.typesFile stuff name) name canonical typed


projectTypeToPkg :: Parse.ProjectType -> Pkg.Name
projectTypeToPkg projectType =
  case projectType of
    Parse.Package pkg -> pkg
    Parse.Application -> Pkg.dummyName



-- Firmiana (JS-b): after a build to JavaScript in which every module compiled, its objects are JavaScript's (Firmiana.BackendMark)
recordBackend :: Bool -> R.Stuff -> Map.Map Module.Name Result -> IO ()
recordBackend typedOutput stuff results =
  if typedOutput || not (all compiled results) then return () else BackendMark.recordJs stuff
  where
    compiled r =
      case r of
        RNew _ _ _ _ -> True
        RSame _ _ _ _ -> True
        RCached _ _ _ -> True
        RForeign _ -> True
        RKernel -> True
        RNotFound _ -> False
        RProblem _ -> False
        RBlocked -> False



-- WRITE DETAILS


writeDetails :: File.Writer R.PROJECT -> R.Stuff -> Details.Details -> Map.Map Module.Name Result -> IO ()
writeDetails writer stuff (Details.Details time outline buildID locals foreigns extras) results =
  CacheStamp.writeStamped writer (R.details stuff) Details.eDetails $
    Details.Details time outline buildID (Map.foldrWithKey addNewLocal locals results) foreigns extras


addNewLocal :: Module.Name -> Result -> Map.Map Module.Name Details.Local -> Map.Map Module.Name Details.Local
addNewLocal name result locals =
  case result of
    RNew  local _ _ _ -> Map.insert name local locals
    RSame local _ _ _ -> Map.insert name local locals
    RCached _ _ _     -> locals
    RNotFound _       -> locals
    RProblem _        -> locals
    RBlocked          -> locals
    RForeign _        -> locals
    RKernel           -> locals



-- FINALIZE EXPOSED


finalizeExposed :: File.Writer R.PROJECT -> R.Root -> DocsGoal docs -> NE.List Module.Name -> Map.Map Module.Name Result -> IO (Either Exit.BuildProblem docs)
finalizeExposed writer root docsGoal exposed results =
  case foldr (addImportProblems results) [] (NE.toList exposed) of
    p:ps ->
      return $ Left $ Exit.BuildProjectProblem (Exit.BP_MissingExposed (NE.List p ps))

    [] ->
      if damagedCache results [] then
        return $ Left $ Exit.BuildProjectProblem Exit.BP_CannotLoadDependencies
      else
      case Map.foldr addErrors [] results of
        []   -> Right <$> _goalFinish docsGoal writer results
        e:es -> return $ Left $ Exit.BuildBadModules root e es


-- Firmiana (INTEG-42): a module was left out because a cached interface could not be read, and no module has an error that
-- says why: elm-stuff/ is damaged. Without this test (as Elm 0.19.3) an application ends in an internal error or drops a
-- root without a word, and a package is reported as built. Beside real errors, blocked modules are normal.
damagedCache :: Map.Map Module.Name Result -> [RootResult] -> Bool
damagedCache results roots =
  (any resultBlocked (Map.elems results) || any rootBlocked roots)
  && null (Map.foldr addErrors [] results)
  && not (any rootFailed roots)


resultBlocked :: Result -> Bool
resultBlocked result =
  case result of
    RBlocked -> True
    _        -> False


rootBlocked :: RootResult -> Bool
rootBlocked root =
  case root of
    ROutsideBlocked -> True
    _               -> False


rootFailed :: RootResult -> Bool
rootFailed root =
  case root of
    ROutsideErr _ -> True
    _             -> False


addErrors :: Result -> [Error.Module] -> [Error.Module]
addErrors result errors =
  case result of
    RNew  _ _ _ _ ->   errors
    RSame _ _ _ _ ->   errors
    RCached _ _ _ ->   errors
    RNotFound _   ->   errors
    RProblem e    -> e:errors
    RBlocked      ->   errors
    RForeign _    ->   errors
    RKernel       ->   errors


addImportProblems :: Map.Map Module.Name Result -> Module.Name -> [(Module.Name, Import.Problem)] -> [(Module.Name, Import.Problem)]
addImportProblems results name problems =
  case $(Map.require 'addImportProblems) name results Module.toChars of
    RNew  _ _ _ _ -> problems
    RSame _ _ _ _ -> problems
    RCached _ _ _ -> problems
    RNotFound p   -> (name, p) : problems
    RProblem _    -> problems
    RBlocked      -> problems
    RForeign _    -> problems
    RKernel       -> problems



-- DOCS


-- | what `fromExposed` does with the docs (T5-A7: a record in place of a GADT, which Firmiana does not have)
data DocsGoal docs =
  DocsGoal
    { _goalNeed :: DocsNeed
    , _goalFinish :: File.Writer R.PROJECT -> Map.Map Module.Name Result -> IO docs
    }


keepDocs :: DocsGoal Docs.Documentation
keepDocs =
  DocsGoal (DocsNeed True) (\_ results -> return (Map.mapMaybe toDocs results))


writeDocs :: FilePath -> DocsGoal ()
writeDocs path =
  DocsGoal (DocsNeed True) (\writer results -> E.writeUgly writer path (Docs.encode (Map.mapMaybe toDocs results)))


ignoreDocs :: DocsGoal ()
ignoreDocs =
  DocsGoal (DocsNeed False) (\_ _ -> return ())


newtype DocsNeed =
  DocsNeed { needsDocs :: Bool }


makeDocs :: DocsNeed -> Can.Module -> IO (Either EDocs.Error (Maybe Docs.Module))
makeDocs (DocsNeed isNeeded) modul =
  if isNeeded then
    do  result <- Docs.fromModule modul
        case result of
          Right docs -> return $ Right (Just docs)
          Left err   -> return $ Left err
  else
    return $ Right Nothing


toDocs :: Result -> Maybe Docs.Module
toDocs result =
  case result of
    RNew  _ _ _ d -> d
    RSame _ _ _ d -> d
    RCached _ _ _ -> Nothing
    RNotFound _   -> Nothing
    RProblem _    -> Nothing
    RBlocked      -> Nothing
    RForeign _    -> Nothing
    RKernel       -> Nothing



--------------------------------------------------------------------------------
------ NOW FOR SOME REPL STUFF -------------------------------------------------
--------------------------------------------------------------------------------


-- FROM REPL


data ReplArtifacts =
  ReplArtifacts
    { _repl_home :: ModuleName.Canonical
    , _repl_modules :: [Module]
    , _repl_localizer :: L.Localizer
    , _repl_annotations :: Map.Map N.Name Can.Annotation
    }


fromRepl :: File.Writer R.PROJECT -> R.Root -> R.Stuff -> Details.Details -> B.ByteString -> IO (Either Exit.Repl ReplArtifacts)
fromRepl writer root stuff details source =
  do  env0 <- makeEnv Reporting.ignorer root stuff details
      -- REPL-FMN: makeEnv adds the overlay directory to an application only; the repl's own project is a package
      env@(Env _ _ _ projectType _ _ _ _) <- withOverlayDir env0
      -- (BITOPS, REPL-BITS) the repl reads its session as a .fmn module for the bitwise operators: the soft imports that parseFor adds
      result <- fmap (PreludeBits.addSoftImport source) <$> Parse.fromByteStringRepl projectType source
      case result of
        Left syntaxError ->
          return $ Left $ Exit.ReplBadInput root source $ Error.BadSyntax syntaxError

        Right modul@(Src.Module _ _ _ imports _ _ _ _ _) ->
          do  dmvar <- Details.loadInterfaces stuff details

              let deps = map Src.getImportName imports
              mvar <- Cell.new Map.empty
              crawlDeps env mvar deps ()

              statuses <- traverse Fork.await =<< Cell.read mvar
              midpoint <- checkMidpoint dmvar statuses

              case midpoint of
                Left problem ->
                  return $ Left $ Exit.ReplProjectProblem problem

                Right foreigns ->
                  do  rmvar <- Cell.newEmpty
                      resultMVars <- Fork.forkWithKey Module.toContext (checkModule writer env foreigns rmvar) statuses
                      Cell.put rmvar resultMVars
                      results <- traverse Fork.await resultMVars
                      writeDetails writer stuff details results
                      depsStatus <- checkDeps stuff resultMVars deps Details.zero
                      finalizeReplArtifacts env source modul depsStatus resultMVars results


withOverlayDir :: Env -> IO Env
withOverlayDir env@(Env key root stuff projectType srcDirs buildID locals foreigns) =
  case projectType of
    Parse.Application -> return env
    Parse.Package _ ->
      do  extra <- Flags.getExtraSrcDir
          let known = [ d | AbsoluteSrcDir d <- srcDirs ]     -- PKG-FMN: makeEnv gave it to a package with .fmn modules
          return $ Env key root stuff projectType (srcDirs ++ [ AbsoluteSrcDir d | Just d <- [extra], d `notElem` known ]) buildID locals foreigns


finalizeReplArtifacts :: Env -> B.ByteString -> Src.Module -> DepsStatus -> ResultDict -> Map.Map Module.Name Result -> IO (Either Exit.Repl ReplArtifacts)
finalizeReplArtifacts env@(Env _ root stuff projectType _ _ _ _) source modul@(Src.Module _ _ _ imports _ _ _ _ _) depsStatus resultMVars results =
  let
    pkg =
      projectTypeToPkg projectType

    compileInput ifaces =
      -- REPL-FMN: as `make` to JavaScript (`a .. b` and `Vector` call constrained functions); plain Elm gets what `compile` gives
      case Compile.compileJs Mode.elm pkg ifaces modul of
        Right (Compile.Artifacts canonical annotations objects) ->
          let
            h = Can._name canonical
            m = Fresh (Src.getName modul) (I.fromModule pkg canonical annotations) objects
            ms = Map.foldrWithKey addInside [] results
          in
          return $ Right $ ReplArtifacts h (m:ms) (L.fromModule modul) annotations

        Left errors ->
          return $ Left $ Exit.ReplBadInput root source errors
  in
  case depsStatus of
    DepsChange ifaces ->
      compileInput ifaces

    DepsSame same cached ->
      do  maybeLoaded <- loadInterfaces stuff same cached
          case maybeLoaded of
            Just ifaces -> compileInput ifaces
            Nothing     -> return $ Left $ Exit.ReplBadCache

    DepsBlock ->
      case Map.foldr addErrors [] results of
        []   -> return $ Left $ Exit.ReplBlocked
        e:es -> return $ Left $ Exit.ReplBadLocalDeps root e es

    DepsNotFound problems ->
      return $ Left $ Exit.ReplBadInput root source $ Error.BadImports $
        toImportErrors env resultMVars imports problems



--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
------ AFTER THIS, EVERYTHING IS ABOUT HANDLING MODULES GIVEN BY FILEPATH ------
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------



-- FIND ROOT


data RootLocation
  = LInside Module.Name
  | LOutside FilePath


findRoots :: Env -> NE.List FilePath -> IO (Either Exit.BuildProjectProblem (NE.List RootLocation))
findRoots env paths =
  do  mvars <- traverse (Fork.fork_ . getRootInfo env) paths
      einfos <- traverse Fork.await mvars
      return $ checkRoots =<< sequence einfos


checkRoots :: NE.List RootInfo -> Either Exit.BuildProjectProblem (NE.List RootLocation)
checkRoots infos =
  let
    toOneOrMore loc@(RootInfo absolute _ _) =
      (absolute, OneOrMore.one loc)

    fromOneOrMore loc locs =
      case locs of
        [] -> Right ()
        loc2:_ -> Left (Exit.BP_MainPathDuplicate (_relative loc) (_relative loc2))
  in
  fmap (\_ -> fmap _location infos) $
    traverse (OneOrMore.destruct fromOneOrMore) $
      Map.fromListWith OneOrMore.more $ map toOneOrMore (NE.toList infos)



-- ROOT INFO


data RootInfo =
  RootInfo
    { _absolute :: FilePath
    , _relative :: FilePath
    , _location :: RootLocation
    }


getRootInfo :: Env -> FilePath -> IO (Either Exit.BuildProjectProblem RootInfo)
getRootInfo env path =
  do  exists <- File.exists path
      if exists
        then getRootInfoHelp env path =<< Dir.canonicalizePath path
        else return (Left (Exit.BP_PathUnknown path))


getRootInfoHelp :: Env -> FilePath -> FilePath -> IO (Either Exit.BuildProjectProblem RootInfo)
getRootInfoHelp (Env _ _ _ _ allSrcDirs _ _ _) path absolutePath =
  do  -- Firmiana (COMPAT-a C3): a root in the overlay directory belongs to that directory alone: a source directory "." holds it too
      extra <- Flags.getExtraSrcDir
      overlay <- isOverlayPath absolutePath
      let srcDirs = if overlay then [ d | d@(AbsoluteSrcDir p) <- allSrcDirs, Just p == extra ] else allSrcDirs
      rootInfoIn srcDirs path absolutePath


rootInfoIn :: [AbsoluteSrcDir] -> FilePath -> FilePath -> IO (Either Exit.BuildProjectProblem RootInfo)
rootInfoIn srcDirs path absolutePath =
  let
    (dirs, file) = FP.splitFileName absolutePath
    (final, ext) = FP.splitExtension file
  in
  if not (File.isSourceExtension ext)
  then
    return $ Left $ Exit.BP_WithBadExtension path
  else
    let
      absoluteSegments = FP.splitDirectories dirs ++ [final]
    in
    case Maybe.mapMaybe (isInsideSrcDirByPath absoluteSegments) srcDirs of
      [] ->
        return $ Right $ RootInfo absolutePath path (LOutside path)

      [(_, Right names)] ->
        do  let name = Module.fromString (S.fromChars (List.intercalate "." names))
            matchingFiles0 <- concat <$> traverse (\d -> File.existingModuleFiles (coerce (toAbsoluteElm d (FP.joinPath names)))) srcDirs
            -- Firmiana (COMPAT-FIX1 (4)): the module rule of `crawlModule` for a root too: an overlay module (Clock, Bits, Vector, ...)
            -- yields to the project's root of the same name
            matchingFiles <- preferProjectFiles matchingFiles0
            case matchingFiles of
              p1:p2:_ ->
                return $ Left $ Exit.BP_RootNameDuplicate name p1 p2

              _ ->
                return $ Right $ RootInfo absolutePath path (LInside name)

      [(s, Left names)] ->
        return $ Left $ Exit.BP_RootNameInvalid path s names

      (s1,_):(s2,_):_ ->
        return $ Left $ Exit.BP_WithAmbiguousSrcDir path s1 s2



isInsideSrcDirByPath :: [String] -> AbsoluteSrcDir -> Maybe (FilePath, Either [String] [String])
isInsideSrcDirByPath segments (AbsoluteSrcDir srcDir) =
  case dropPrefix (FP.splitDirectories srcDir) segments of
    Nothing ->
      Nothing

    Just names ->
      if all isGoodName names
      then Just (srcDir, Right names)
      else Just (srcDir, Left names)


isGoodName :: [Char] -> Bool
isGoodName name =
  case name of
    [] ->
      False

    char:chars ->
      Char.isUpper char && all (\c -> Char.isAlphaNum c || c == '_') chars


-- INVARIANT: Dir.canonicalizePath has been run on both inputs
--
dropPrefix :: [FilePath] -> [FilePath] -> Maybe [FilePath]
dropPrefix roots paths =
  case roots of
    [] ->
      Just paths

    r:rs ->
      case paths of
        []   -> Nothing
        p:ps -> if r == p then dropPrefix rs ps else Nothing



-- CRAWL ROOTS


data RootStatus
  = SInside Module.Name
  | SOutsideOk Details.Local B.ByteString Src.Module
  | SOutsideErr Error.Module


crawlRoot :: Env -> Cell.Cell StatusDict -> RootLocation -> IO RootStatus
crawlRoot env@(Env _ _ _ projectType _ buildID _ _) mvar root =
  case root of
    LInside name ->
      do  statusDict <- Cell.take mvar
          statusMVar <- Fork.fork (Module.toContext name) $ crawlModule env mvar (DocsNeed False) name
          Cell.put mvar (Map.insert name statusMVar statusDict)
          _ <- Fork.await statusMVar
          return (SInside name)

    LOutside path ->
      do  time <- File.getTime path
          source <- File.readUtf8 path
          result <- parseFor path projectType source
          case result of
            Right modul@(Src.Module _ _ _ imports values _ _ _ _) ->
              do  let deps = map Src.getImportName imports
                  let local = Details.Local path time deps (any isMain values) buildID buildID
                  crawlDeps env mvar deps (SOutsideOk local source modul)

            Left syntaxError ->
              return $ SOutsideErr $
                Error.Module (Module.fromString [S.ascii|???|]) path time source (Error.BadSyntax syntaxError)



-- CHECK ROOTS


data RootResult
  = RInside Module.Name
  | ROutsideOk Module.Name I.Interface Opt.LocalGraph
  | ROutsideErr Error.Module
  | ROutsideBlocked


checkRoot :: File.Writer R.PROJECT -> Env -> ResultDict -> RootStatus -> IO RootResult
checkRoot writer env@(Env _ _ stuff _ _ _ _ _) results rootStatus =
  case rootStatus of
    SInside name ->
      return (RInside name)

    SOutsideErr err ->
      return (ROutsideErr err)

    SOutsideOk local@(Details.Local path time deps _ _ lastCompile) source modul@(Src.Module _ _ _ imports _ _ _ _ _) ->
      do  hidden <- hiddenImports env path imports      -- Firmiana (fix/elm-strict)
          depsStatus <- if null hidden then checkDeps stuff results deps lastCompile else return DepsBlock
          case hidden of
           h : hs ->
            do  (env', results') <- withoutHidden env results (map fst (h : hs))
                return $ ROutsideErr $ Error.Module (Src.getName modul) path time source $
                  Error.BadImports (toImportErrors env' results' imports (NE.List h hs))
           [] ->
            case depsStatus of
              DepsChange ifaces ->
                compileOutside writer env local source ifaces modul

              DepsSame same cached ->
                do  maybeLoaded <- loadInterfaces stuff same cached
                    case maybeLoaded of
                      Nothing     -> return ROutsideBlocked
                      Just ifaces -> compileOutside writer env local source ifaces modul

              DepsBlock ->
                return ROutsideBlocked

              DepsNotFound problems ->
                return $ ROutsideErr $ Error.Module (Src.getName modul) path time source $
                    Error.BadImports (toImportErrors env results imports problems)


compileOutside :: File.Writer R.PROJECT -> Env -> Details.Local -> B.ByteString -> Map.Map Module.Name I.Interface -> Src.Module -> IO RootResult
compileOutside writer (Env key _ stuff projectType _ _ _ _) (Details.Local path time _ _ _ _) source ifaces modul =
  let
    pkg = projectTypeToPkg projectType
    name = Src.getName modul
  in
  do  typedOutput <- Flags.getTypedOutput
      -- Firmiana (COMPAT-FIX1 (5)): a root outside the source directories, which Elm accepts, is compiled with its types in a build
      -- to C and its `.types` dump registered, as `compile` does for the project's modules: the C generator finds its `main`
      let fmn = isFmnPath path
      if typedOutput
        then
          case Compile.compileTypedWith (Mode.Mode fmn fmn False) pkg ifaces modul of
            Right (Compile.Artifacts canonical annotations objects, typed) ->
              do  writeTypes writer stuff name canonical typed
                  Reporting.report key Reporting.BDone
                  return $ ROutsideOk name (I.fromModule pkg canonical annotations) objects

            Left errors ->
              return $ ROutsideErr $ Error.Module name path time source errors
        else
          case Compile.compileWith (Mode.Mode fmn False False) pkg ifaces modul of   -- Firmiana (fix/elm-mode; never the overlay)
            Right (Compile.Artifacts canonical annotations objects) ->
              do  Reporting.report key Reporting.BDone
                  return $ ROutsideOk name (I.fromModule pkg canonical annotations) objects

            Left errors ->
              return $ ROutsideErr $ Error.Module name path time source errors



-- TO ARTIFACTS


data Root
  = Inside Module.Name
  | Outside Module.Name I.Interface Opt.LocalGraph


toArtifacts :: Env -> Dependencies -> Map.Map Module.Name Result -> NE.List RootResult -> Either Exit.BuildProblem Artifacts
toArtifacts (Env _ root _ projectType _ _ _ _) foreigns results rootResults =
  if damagedCache results (NE.toList rootResults) then
    Left (Exit.BuildProjectProblem Exit.BP_CannotLoadDependencies)     -- Firmiana (INTEG-42)
  else
  case gatherProblemsOrMains results rootResults of
    Left (NE.List e es) ->
      Left (Exit.BuildBadModules root e es)

    Right roots ->
      Right $ Artifacts (projectTypeToPkg projectType) foreigns roots $
        Map.foldrWithKey addInside (foldr addOutside [] rootResults) results


gatherProblemsOrMains :: Map.Map Module.Name Result -> NE.List RootResult -> Either (NE.List Error.Module) (NE.List Root)
gatherProblemsOrMains results (NE.List rootResult rootResults) =
  let
    addResult result (es, roots) =
      case result of
        RInside n        -> (  es, Inside n      : roots)
        ROutsideOk n i o -> (  es, Outside n i o : roots)
        ROutsideErr e    -> (e:es,                 roots)
        ROutsideBlocked  -> (  es,                 roots)

    errors = Map.foldr addErrors [] results
  in
  case (rootResult, foldr addResult (errors, []) rootResults) of
    (RInside n       , (  [], ms)) -> Right (NE.List (Inside n) ms)
    (RInside _       , (e:es, _ )) -> Left  (NE.List e es)
    (ROutsideOk n i o, (  [], ms)) -> Right (NE.List (Outside n i o) ms)
    (ROutsideOk _ _ _, (e:es, _ )) -> Left  (NE.List e es)
    (ROutsideErr e   , (  es, _ )) -> Left  (NE.List e es)
    (ROutsideBlocked , (  [], _ )) -> $(Crash.crash 'gatherProblemsOrMains) "seems like elm-stuff/ is corrupted"
    (ROutsideBlocked , (e:es, _ )) -> Left  (NE.List e es)


addInside :: Module.Name -> Result -> [Module] -> [Module]
addInside name result modules =
  case result of
    RNew  _ iface objs _ -> Fresh name iface objs : modules
    RSame _ iface objs _ -> Fresh name iface objs : modules
    RCached main _ mvar  -> Cached name main mvar : modules
    RNotFound _          -> $(Crash.crash 'addInside) (badInside name)
    RProblem _           -> $(Crash.crash 'addInside) (badInside name)
    RBlocked             -> $(Crash.crash 'addInside) (badInside name)
    RForeign _           -> modules
    RKernel              -> modules


badInside :: Module.Name -> [Char]
badInside name =
  "Error from `" ++ Module.toChars name ++ "` should have been reported already."


addOutside :: RootResult -> [Module] -> [Module]
addOutside root modules =
  case root of
    RInside _                  -> modules
    ROutsideOk name iface objs -> Fresh name iface objs : modules
    ROutsideErr _              -> modules
    ROutsideBlocked            -> modules
