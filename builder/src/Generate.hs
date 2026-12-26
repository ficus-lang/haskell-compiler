{-# LANGUAGE BangPatterns, TemplateHaskell #-}
module Generate
  ( debug
  , dev
  , prod
  , c
  , managerOrder
  , optimizeCheck
  , duplicatePortProblem
  , rootMains
  , typeDumps
  , repl
  )
  where


import Prelude hiding (cycle, print)
import Control.Monad (liftM2)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Map.Utils as Map
import qualified Data.Maybe as Maybe
import qualified Data.NonEmptyList as NE
import qualified System.Directory as Dir
import qualified System.FilePath as FP

import qualified ThreadSafe.Cell as Cell
import qualified ThreadSafe.Fork as Fork

import qualified AST.Derive as Derive
import qualified AST.Members as Members
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Firmiana.Mono.Overlay as Overlay
import qualified Firmiana.JsElab as JsElab
import qualified Firmiana.JsEqCheck as JsEqCheck
import qualified Firmiana.JsOverlay as JsO
import qualified Firmiana.Ports as Ports
import qualified Firmiana.Mono.ManagerOrder as ManagerOrder
import qualified Build
import qualified Elm.Compiler.Type.Extract as Extract
import qualified Elm.Details as Details
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified File
import qualified Generate.C as GC
import qualified Generate.JavaScript as JS
import qualified Generate.Mode as Mode
import qualified AST.Constraints as Constraints
import qualified AST.Selectors as Selectors
import qualified Nitpick.Constraints as NitpickConstraints
import qualified Nitpick.Debug as Nitpick
import qualified Nitpick.Extern as NitpickExtern
import qualified Reporting.Exit as Exit
import qualified Reporting.Task as Task
import qualified Root as R
import qualified String as S


-- NOTE: This is used by Make, Repl, and Reactor right now. But it may be
-- desireable to have Repl and Reactor to keep foreign objects in memory
-- to make things a bit faster?



-- GENERATORS


type Task a =
  Task.Task Exit.Generate a


debug :: Maybe Bool -> R.Stuff -> Details.Details -> Build.Artifacts -> Task B.Builder
debug domRecover stuff details (Build.Artifacts pkg ifaces roots modules) =
  do  objects <- finalizeObjects =<< loadObjects stuff details modules     -- T5-A5: every fork of loadObjects is awaited
      types   <- loadTypes stuff ifaces modules
      checkForExterns pkg objects roots
      checkForConstraints objects
      checkForEq pkg objects roots
      let mode = Mode.Dev (Just types)
      let graph = objectsToGlobalGraph objects
      let mains = gatherMains pkg objects roots
      return $ JS.generate domRecover mode graph mains


dev :: Maybe Bool -> R.Stuff -> Details.Details -> Build.Artifacts -> Task B.Builder
dev domRecover stuff details (Build.Artifacts pkg _ roots modules) =
  do  objects <- finalizeObjects =<< loadObjects stuff details modules
      checkForExterns pkg objects roots
      checkForConstraints objects
      checkForEq pkg objects roots
      let mode = Mode.Dev Nothing
      let graph = objectsToGlobalGraph objects
      let mains = gatherMains pkg objects roots
      return $ JS.generate domRecover mode graph mains


prod :: Maybe Bool -> R.Stuff -> Details.Details -> Build.Artifacts -> Task B.Builder
prod domRecover stuff details (Build.Artifacts pkg _ roots modules) =
  do  objects <- finalizeObjects =<< loadObjects stuff details modules
      checkForDebugUses objects
      checkForExterns pkg objects roots
      checkForConstraints objects
      checkForEq pkg objects roots
      let graph = objectsToGlobalGraph objects
      let mode = Mode.Prod (Mode.shortenFieldNames graph)
      let mains = gatherMains pkg objects roots
      return $ JS.generate domRecover mode graph mains


-- Firmiana: `--output=x.types`: the type dumps that Build wrote for the project modules
typeDumps :: R.Stuff -> Build.Artifacts -> IO B.Builder
typeDumps stuff (Build.Artifacts _ _ _ modules) =
  do  let names = List.sort (filter (\n -> Module.toChars n `notElem` Overlay.supportModuleNames) (map moduleName modules))
      dumps <- traverse (\n -> (,) n <$> readDump stuff n) names
      -- H21: the sorts of the overlay import the overlay's `Vector`, so it is part of every build to C; it is listed only when a module of
      -- the project uses it (a `Vector` of the project itself has no `fmnVectorOverlay`)
      let overlayVector (n, bs) = Module.toChars n == "Vector" && BC.pack "id: author/project:Vector.fmnVectorOverlay" `BS.isInfixOf` bs
          others = [ bs | (n, bs) <- dumps, Module.toChars n /= "Vector" ]
          unused (n, bs) = overlayVector (n, bs) && not (any (BC.pack "author/project:Vector." `BS.isInfixOf`) others)
          parts = [ B.byteString bs <> B.char7 '\n' | d@(_, bs) <- dumps, not (unused d) ]
      packages <- packageDumps stuff
      return (mconcat parts <> packages)


-- the dumps of the package modules (typed mode recompiled them from source)
packageDumps :: R.Stuff -> IO B.Builder
packageDumps stuff =
  do  let root = R.packageTypesDir stuff
      found <- Dir.doesDirectoryExist root
      if not found
        then return mempty
        else
          do  files <- listDumps root
              parts <- traverse (readPackageDump root) files
              return (mconcat parts)


listDumps :: FilePath -> IO [FilePath]
listDumps dir =
  do  entries <- List.sort <$> Dir.listDirectory dir
      concat <$> traverse (listEntry dir) entries


listEntry :: FilePath -> FilePath -> IO [FilePath]
listEntry dir entry =
  do  let path = dir FP.</> entry
      isDir <- Dir.doesDirectoryExist path
      if isDir
        then listDumps path
        else return [ path | FP.takeExtension path == ".types" ]


readPackageDump :: FilePath -> FilePath -> IO B.Builder
readPackageDump root path =
  do  bytes <- File.readUtf8 path
      let package = List.intercalate "/" (take 2 (FP.splitDirectories (FP.makeRelative root path)))
      return (B.string7 ("-- package " ++ package ++ "\n") <> B.byteString bytes <> B.char7 '\n')


moduleName :: Build.Module -> Module.Name
moduleName modul =
  case modul of
    Build.Fresh name _ _ -> name
    Build.Cached name _ _ -> name


readDump :: R.Stuff -> Module.Name -> IO BS.ByteString
readDump stuff name =
  do  let path = R.typesFile stuff name
      found <- File.exists path
      if found
        then File.readUtf8 path
        else return (BC.pack ("-- module " ++ Module.toChars name ++ ": no type dump (module was cached)"))


-- Firmiana: C back end (milestone 1: a dump of the reachable optimized graph)
c :: R.Stuff -> Details.Details -> Build.Artifacts -> Task B.Builder
c stuff details (Build.Artifacts pkg _ roots modules) =
  do  objects <- finalizeObjects =<< loadObjects stuff details modules
      let graph = objectsToGlobalGraph objects
      let mains = gatherMains pkg objects roots
      return $ GC.dump graph mains


-- Firmiana effects E2: the order of the effect managers and ports, as the JS generator emits them (Firmiana.Mono.ManagerOrder)
managerOrder :: R.Stuff -> Details.Details -> Build.Artifacts -> Task [ManagerOrder.Entry]
managerOrder stuff details (Build.Artifacts pkg _ roots modules) =
  do  objects <- finalizeObjects =<< loadObjects stuff details modules
      let graph = objectsToGlobalGraph objects
      let mains = gatherMains pkg objects roots
      return $ ManagerOrder.managerOrder graph (Map.keys mains)


-- Firmiana COMPAT-2 (#2163, #2324): `--optimize` refuses `Debug` whatever the output is (Elm checks only when it writes JavaScript)
optimizeCheck :: R.Stuff -> Details.Details -> Build.Artifacts -> Task ()
optimizeCheck stuff details (Build.Artifacts _ _ _ modules) =
  checkForDebugUses =<< finalizeObjects =<< loadObjects stuff details modules


-- Firmiana COMPAT-2 (#1450): the report for ports of one name (Firmiana.Ports.duplicateNames of `managerOrder`)
duplicatePortProblem :: R.Stuff -> Details.Details -> Build.Artifacts -> [String] -> Task String
duplicatePortProblem stuff details (Build.Artifacts pkg _ roots modules) names =
  do  objects <- finalizeObjects =<< loadObjects stuff details modules
      return $ Ports.duplicateProblem (objectsToGlobalGraph objects) (Map.keys (gatherMains pkg objects roots)) names


repl :: R.Stuff -> Details.Details -> Bool -> Build.ReplArtifacts -> N.Name -> Task B.Builder
repl stuff details ansi (Build.ReplArtifacts home modules localizer annotations) name =
  do  objects <- finalizeObjects =<< loadObjects stuff details modules
      let graph = objectsToGlobalGraph objects
      return $ JS.generateForRepl ansi localizer graph home name $
        $(Map.require 'repl) name annotations N.toChars



-- CHECK FOR DEBUG


checkForDebugUses :: Objects -> Task ()
checkForDebugUses (Objects _ locals) =
  -- (COMPAT-2) the modules that Firmiana adds to a C build are not the project's (the Browser one has a Debug.todo)
  case filter (\m -> Module.toChars m `notElem` Overlay.supportModuleNames) (Map.keys (Map.filter Nitpick.hasDebugUses locals)) of
    []   -> return ()
    m:ms -> Task.throw (Exit.GenerateCannotOptimizeDebugValues m ms)



-- Firmiana (FFI-a1, FFI-D9): the JavaScript backend has no C FFI: a build that reaches an `extern` from a main is refused
checkForExterns :: Pkg.Name -> Objects -> NE.List Build.Root -> Task ()
checkForExterns pkg objects roots =
  let
    graph = objectsToGlobalGraph objects
    mains = [ Opt.Global home N.main | home <- Map.keys (gatherMains pkg objects roots) ]
  in
  case NitpickExtern.reachedExterns graph mains of
    [] -> return ()
    externs -> Task.throw (Exit.GenerateCFfi externs)


-- Firmiana (ATTACH A2): a constrained function (AST.Constraints) cannot be called from JavaScript yet
checkForConstraints :: Objects -> Task ()
checkForConstraints (Objects (Opt.GlobalGraph foreignNodes _) locals) =
  -- (JS-d1) a constrained definition whose calls were all elaborated (Firmiana.JsElab.allowed) is not refused
  case filter (\g -> not (jsOverlayOwn g) && not (JsElab.allowed foreignNodes locals g)) (concatMap NitpickConstraints.constrainedNodes (foreignNodes : map (\(Opt.LocalGraph _ nodes _) -> nodes) (Map.elems locals))) of
    [] -> return ()
    globals ->
      -- Firmiana (A4a): a type with a `derive` line has its own report
      case [ Module.toChars home ++ "." ++ tipe ++ " derives " ++ members | Opt.Global (ModuleName.Canonical _ home) name <- globals, Just (tipe, members) <- [Derive.markerText name] ] of
        [] -> Task.throw (Exit.GenerateConstrainedFunctions (List.sort (map toChars globals)))
        derived -> Task.throw (Exit.GenerateDerivedMembers (List.sort derived))
  where
    -- JS-a: a JavaScript overlay module with kernels (Firmiana.JsOverlay; its marker constructor present, so not a project module of the
    -- same name): its own uses (the literal `zero = 0` at the sized type) are generated as they are, the members are kernels
    jsOverlayOwn (Opt.Global home@(ModuleName.Canonical p h) _) =
      Maybe.fromMaybe False $
        do  o <- JsO.overlayOf (Pkg.toChars p) (Module.toChars h)
            m <- JsO.joMarker o
            Opt.LocalGraph _ nodes _ <- Map.lookup h locals
            return (Map.member (Opt.Global home (N.fromString (S.fromChars m))) nodes)
    globalHome (Opt.Global h _) = h
    toChars global@(Opt.Global (ModuleName.Canonical _ home) name)
      -- Firmiana (A5b): a selector
      | Selectors.isAttachedHome (globalHome global) = "the attached function `" ++ N.toChars name ++ "` by its bare name"
      | name == Constraints.customOperators = Module.toChars home ++ ": operators on custom types (`+`, `<`, `==`, ...)"
      | JsElab.isRefusal name = JsElab.refusalText name
      -- Firmiana (A5a, D6): an inferred `where` that the elaboration (JS-d3, rule 5) did not give its hidden parameters
      | Constraints.splitInferredMarker name /= Nothing =
          let def = maybe name id (Constraints.splitInferredMarker name) in
          Module.toChars home ++ "." ++ Members.displayName def ++ " (no type annotation, and the attached functions it needs"
            ++ " are not known: if the program compiles to C, please report it as a compiler bug)"
      | otherwise = Module.toChars home ++ "." ++ Members.displayName name



-- Firmiana (JS-d3, scope 5): a type with its own `eq` that reaches a function comparing at a type variable with Elm's
-- structural `==` (List.member, a polymorphic `==`): Firmiana.JsEqCheck over the facts of the elaborated modules
checkForEq :: Pkg.Name -> Objects -> NE.List Build.Root -> Task ()
checkForEq pkg objects@(Objects (Opt.GlobalGraph foreignNodes _) locals) roots =
  let
    nodes = Map.unions (foreignNodes : map (\(Opt.LocalGraph _ ns _) -> ns) (Map.elems locals))
    mains = [ Opt.Global home (N.fromString (S.fromChars "main")) | home <- Map.keys (gatherMains pkg objects roots) ]
  in
  case JsEqCheck.check nodes mains JsElab.stampName of
    [] -> return ()
    refusals -> Task.throw (Exit.GenerateConstrainedFunctions (List.sort refusals))



-- GATHER MAINS


gatherMains :: Pkg.Name -> Objects -> NE.List Build.Root -> Map.Map ModuleName.Canonical Opt.Main
gatherMains pkg (Objects _ locals) roots =
  Map.fromList $ Maybe.mapMaybe (lookupMain pkg locals) (NE.toList roots)


lookupMain :: Pkg.Name -> Map.Map Module.Name Opt.LocalGraph -> Build.Root -> Maybe (ModuleName.Canonical, Opt.Main)
lookupMain pkg locals root =
  let
    toPair name (Opt.LocalGraph maybeMain _ _) =
      (,) (ModuleName.Canonical pkg name) <$> maybeMain
  in
  case root of
    Build.Inside  name     -> toPair name =<< Map.lookup name locals
    Build.Outside name _ g -> toPair name g



-- | WEB-html: the main of each root module, from the local graphs only (Make reads main's type to choose the output of `make`
-- without --output: a Cli.program's message type is Cli.Msg)
rootMains :: R.Stuff -> Build.Artifacts -> Task (Map.Map ModuleName.Canonical Opt.Main)
rootMains stuff (Build.Artifacts pkg _ roots modules) =
  Task.eio id $
  do  mvars <- traverse (loadObject stuff) modules
      locals <- traverse Fork.await (Map.fromList mvars)
      case sequence locals of
        Just loaded -> return (Right (Map.fromList (Maybe.mapMaybe (lookupMain pkg loaded) (NE.toList roots))))
        Nothing -> return (Left Exit.GenerateCannotLoadArtifacts)



-- LOADING OBJECTS


data LoadingObjects =
  LoadingObjects
    { _foreign_mvar :: Fork.SafeMVar (Maybe Opt.GlobalGraph)
    , _local_mvars :: Map.Map Module.Name (Fork.SafeMVar (Maybe Opt.LocalGraph))
    }


loadObjects :: R.Stuff -> Details.Details -> [Build.Module] -> Task LoadingObjects
loadObjects stuff details modules =
  Task.io $
  do  mvar <- Details.loadObjects stuff details
      mvars <- traverse (loadObject stuff) modules
      return $ LoadingObjects mvar (Map.fromList mvars)


loadObject :: R.Stuff -> Build.Module -> IO (Module.Name, Fork.SafeMVar (Maybe Opt.LocalGraph))
loadObject stuff modul =
  case modul of
    Build.Fresh  name _ graph -> (,) name <$> Fork.cached (Just graph)
    Build.Cached name _ _     -> (,) name <$> Fork.fork (Module.toContext name) (File.readBytes Opt.dLocalGraph (R.elmo stuff name))



-- FINALIZE OBJECTS


data Objects =
  Objects
    { _foreign :: Opt.GlobalGraph
    , _locals :: Map.Map Module.Name Opt.LocalGraph
    }


finalizeObjects :: LoadingObjects -> Task Objects
finalizeObjects (LoadingObjects mvar mvars) =
  Task.eio id $
  do  result  <- Fork.await mvar
      results <- traverse Fork.await mvars
      case liftM2 Objects result (sequence results) of
        Just loaded -> return (Right loaded)
        Nothing     -> return (Left Exit.GenerateCannotLoadArtifacts)


objectsToGlobalGraph :: Objects -> Opt.GlobalGraph
objectsToGlobalGraph (Objects globals locals) =
  foldr Opt.addLocalGraph globals locals



-- LOAD TYPES


loadTypes :: R.Stuff -> Map.Map ModuleName.Canonical I.DependencyInterface -> [Build.Module] -> Task Extract.Types
loadTypes stuff ifaces modules =
  Task.eio id $
  do  mvars <- traverse (loadTypesHelp stuff) modules
      let !foreigns = Extract.mergeMany (Map.elems (Map.mapWithKey Extract.fromDependencyInterface ifaces))
      results <- traverse Fork.await mvars
      case sequence results of
        Just ts -> return (Right (Extract.merge foreigns (Extract.mergeMany ts)))
        Nothing -> return (Left Exit.GenerateCannotLoadArtifacts)


loadTypesHelp :: R.Stuff -> Build.Module -> IO (Fork.SafeMVar (Maybe Extract.Types))
loadTypesHelp stuff modul =
  case modul of
    Build.Fresh name iface _ ->
      Fork.cached $ Just $ Extract.fromInterface name iface

    Build.Cached name _ ciMVar ->
      do  cachedInterface <- Cell.read ciMVar
          case cachedInterface of
            Build.Unneeded ->
              Fork.fork (Module.toContext name) $
                do  maybeIface <- File.readBytes I.dInterface (R.elmi stuff name)
                    return $ Extract.fromInterface name <$> maybeIface

            Build.Loaded iface ->
              Fork.cached $ Just (Extract.fromInterface name iface)

            Build.Corrupted ->
              Fork.cached Nothing
