{-# LANGUAGE OverloadedStrings, PatternGuards #-}
module Make
  ( Flags(..)
  , Output(..)
  , ReportType(..)
  , run
  , runOnce
  , Refused
  , restart
  , reportType
  , output
  , docsFile
  , domRecoverParser
  , writeJsOverlays
  , writePackageOverlays
  -- PG-SMALL: the parts of the JavaScript path that PageMain takes
  , getStyle
  , getMode
  , DesiredMode(..)
  , getExposed
  , buildExposed
  , buildPaths
  , getMains
  , getNoMains
  , toBuilder
  , generate
  )
  where


import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import System.IO (hFlush, hPutStrLn, stderr, stdout)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.NonEmptyList as NE
import qualified System.Directory as Dir
import qualified System.Environment
import qualified System.FilePath as FP
import qualified System.Info as Info

import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified Elm.ModuleName as ModuleName
import qualified Build
import qualified Elm.Details as Details
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Firmiana.CorePackages as CorePackages
import qualified Firmiana.FmnPackage as FmnPackage
import qualified Firmiana.DevBuild as DevBuild
import qualified Firmiana.Flags as Flags
import qualified GitCommands
import qualified Firmiana.Mono.CGen as CGen
import Firmiana.Mono.CGen.Pieces (CText(..))
import qualified Firmiana.Mono.CGen.Pieces as Pieces
import qualified Firmiana.Timings as Timings
import qualified Firmiana.Mono.VecView as VecView
import qualified Firmiana.Mono.Utf8 as Utf8
import qualified Firmiana.Mono.Stdin as Stdin
import qualified Firmiana.Mono.WebHttp as WebHttp
import qualified Firmiana.Mono.WebFile as WebFile
import qualified Firmiana.Mono.Facts as Facts
import qualified Firmiana.Mono.Ir as Mono
import qualified Firmiana.Mono.Members as MonoMembers
import qualified Firmiana.Mono.LeafSplit as LeafSplit
import qualified Firmiana.Mono.ModelUnpack as ModelUnpack
import qualified Firmiana.Mono.ManagerTable as ManagerTable
import qualified Firmiana.Mono.Markdown as Markdown
import qualified Firmiana.Mono.Marks as Marks
import qualified Firmiana.Mono.MtSelect as MtSelect
import qualified Firmiana.Mono.Modules as Modules
import qualified Firmiana.Mono.Overlay as Overlay
import qualified Firmiana.Mono.Concurrent as Conc
import qualified Firmiana.Mono.Lazy as Lazy
import qualified Firmiana.IterOverlay as IterOverlay
import qualified Firmiana.Mono.FileSystem as FsOverlay
import qualified Firmiana.Mono.Io as Io
import qualified Firmiana.Mono.HostApi as HostApi
import qualified Firmiana.Mono.HostServices as HostServices
import qualified Firmiana.Mono.GuiAllow as GuiAllow
import qualified Firmiana.JsOverlay as JsO
import qualified Firmiana.Mono.Print as Print
import qualified Firmiana.Mono.PortsHeader as PortsHeader
import qualified Firmiana.Mono.Rc as Rc
import qualified Firmiana.Mono.Inline as Inline
import qualified Firmiana.Mono.InlineMatch as InlineMatch
import qualified Firmiana.Mono.Known as Known
import qualified Firmiana.Mono.KnownAlt as KnownAlt
import qualified Firmiana.Mono.ListFuse as ListFuse
import qualified Firmiana.Mono.IterState as IterState
import qualified Firmiana.Mono.RecAbi as RecAbi
import qualified Firmiana.Mono.Twin as Twin
import qualified Firmiana.Mono.Unbox as Unbox
import qualified Firmiana.Mono.UnboxClosureCheck as UnboxClosureCheck
import qualified Firmiana.Mono.RcCheck as RcCheck
import qualified Firmiana.Mono.ReprCheck as ReprCheck
import qualified Firmiana.Mono.Cte as Cte
import qualified Firmiana.Mono.Erase as Erase
import qualified Firmiana.Mono.Hoist as Hoist
import qualified Firmiana.Mono.InitSplit as InitSplit
import qualified Firmiana.Mono.LiftConst as LiftConst
import qualified Firmiana.Mono.HoistCheck as HoistCheck
import qualified Firmiana.Mono.RangeGuard as RangeGuard
import qualified Firmiana.Mono.RangeGuardCheck as RangeGuardCheck
import qualified Firmiana.Mono.ReadOrder as ReadOrder
import qualified Firmiana.Mono.ReadOrderFault as ReadOrderFault
import qualified Firmiana.Mono.StrideGuard as StrideGuard
import qualified Firmiana.Mono.StrideGuardCheck as StrideGuardCheck
import qualified Firmiana.Mono.Spec as Spec
import qualified File
import qualified Generate
import qualified Generate.Html as Html
import qualified Firmiana.Ports as Ports
import qualified MakeRefusals as Refusals
import qualified CheckFallback
import qualified DevMode
import qualified GuiApp
import qualified HostReactor
import qualified Firmiana.Dist as Dist
import qualified Native
import qualified NativeFfi
import qualified FfiProject
import qualified ShimCheck
import qualified Firmiana.Mono.ExternCheck as ExternCheck
import qualified NativeHarden
import qualified NativeChoice
import qualified NativeSplit
import qualified Win64
import qualified Threads
import qualified Reporting
import qualified Wasm
import qualified WebHtml
import qualified Reporting.Exit as Exit
import qualified Reporting.Task as Task
import qualified Root as R
import Terminal (Parser(..))



readMaybeInt :: String -> Maybe Int
readMaybeInt s = case reads s of { [(k, "")] -> Just k; _ -> Nothing }


-- Firmiana: report problems of the specializer or the C generator and stop
failWith :: [String] -> Task a
failWith msgs =
  Task.throw (Exit.MakeFirmiana (maybe msgs return (Markdown.refusal msgs)))



-- FLAGS


data Flags =
  Flags
    { _debug :: Bool
    , _optimize :: Bool
    , _output :: Maybe Output
    , _report :: Maybe ReportType
    , _docs :: Maybe FilePath
    , _rc :: Bool                -- Firmiana: --output=x.c with reference counting (stage iv, `--rc`)
    , _noRc :: Bool              -- Firmiana: --output=x.c without counts (`--no-rc`): the permanent oracle
    , _cc :: Maybe String        -- DX0: the C compiler of `--output=NAME` (Native: else $CC, else cc)
    , _target :: Maybe Wasm.Target  -- W0: `--target=wasm` with `--output=NAME.wasm` (Wasm), else native
    , _appId :: Maybe String     -- GUI-R1: `--id`, with `--output=NAME.gui`
    , _domRecover :: Maybe Bool  -- COMPAT-3: `--dom-recover=on|off` (Firmiana.JsDomPatch: default off for JavaScript, on for WASM)
    , _offline :: Bool           -- REG-R1: `--offline`: no server, git packages from the cache only
    , _locked :: Bool            -- REG-R1: `--locked`: firmiana.lock must not change
    , _small :: Bool             -- WASM-SIZE-1: `--small`: the smallest WebAssembly page (WasmSize); other outputs ignore it
    , _dev :: Bool               -- DEV-1: `--dev`: a development build (DevMode); an executable is one without it, unless --optimize
    }


-- | Firmiana: is `--output=x.c` counted when neither `--rc` nor `--no-rc` is given? (S5: the flip of this default is a commit of its own)
rcDefault :: Bool
rcDefault = True


data Output
  = JS FilePath
  | Html FilePath
  | C FilePath                 -- the dump of the optimized graph (milestone 1), `--output=x.optc`
  | FmnC FilePath              -- the generated C of the specializer (stage iii), `--output=x.c`
  | Exe FilePath Bool          -- DX0: an executable (`--output=NAME`, no extension): the C of FmnC, then the C compiler (Native);
                               -- False: no line `Main ───> NAME` at the end (`fmn run`: NAME is a temporary file)
  | Page FilePath Bool Bool    -- WEB-html: a page over the WASM reactor: `--output=NAME.html --target=wasm` (False: NAME.html,
                               -- NAME.mjs and NAME.wasm), or `make` without --output (True: index.html with the shim and the .wasm inside)
                               -- the second Bool: --target=wasm was given (a Cli.program found instead gives NAME.wasm)
  | Gui FilePath               -- GUI-R1: `--output=NAME.gui`, a packed desktop app (GuiApp): `run` builds it as an embedded Page
  | Types FilePath
  | Mono FilePath
  | DevNull


data ReportType
  = Json



-- RUN


type Task a = Task.Task Exit.Make a


-- | WIN-D3: on Windows an executable without --target is a Windows program (Win64.hostTarget)
run :: [FilePath] -> Flags -> IO ()
run paths flags =
  runOnce paths flags >>= mapM_ restart


-- | CHECK-FALLBACK: the result: an internal checker refused the program, and `restart` can build it again without the pass at fault
-- (`Run.run` calls it when its stdout is the program's again)
runOnce :: [FilePath] -> Flags -> IO (Maybe Refused)
runOnce paths flags =
  runFor paths flags { _target = Win64.hostTarget (windowsOut (_output flags)) (_target flags) }


data Refused = Refused Reporting.Style [String] Exit.Make


-- | ends as the run that is accepted, or with the refusal when none can be started
restart :: Refused -> IO ()
restart (Refused style msgs problem) =
  do  CheckFallback.restart msgs
      Reporting.attemptWithStyle style Exit.makeToReport (return (Left problem))


-- | the result of a build: refused, or done (runHelp)
settled :: Reporting.Style -> Either Exit.Make (Maybe FilePath) -> IO (Either Exit.Make (Either Refused (Maybe FilePath)))
settled style result =
  case result of
    Left problem -> maybe (Left problem) (\msgs -> Right (Left (Refused style msgs problem))) <$> CheckFallback.pending
    Right again -> return (Right (Right again))


runFor :: [FilePath] -> Flags -> IO (Maybe Refused)
runFor paths flags1@(Flags debug optimize maybeOutput1 report _ _ _ ccFlag target1 idFlag _ _ _ _ dev) =
  do  style <- getStyle report
      -- WEB-html: the output of a page (--output=NAME.html --target=wasm) and of `make` without --output (WebHtml.defaultOutput)
      maybeRoot <- R.findRoot
      -- GUI-R1: --output=NAME.gui is checked first (GuiApp.prepare), then built as the embedded page, which is packed after
      gui <- case maybeOutput1 of
               _ | Just problem <- Win64.outputProblem target1 (windowsOut maybeOutput1) -> return (Left problem)     -- WIN-A
               Just (Gui out) -> fmap Just <$> GuiApp.prepare out idFlag paths debug target1
               _ | Maybe.isJust idFlag -> return (Left GuiApp.idWithoutGuiProblem)
               _ -> return (Right Nothing)
      (maybeOutput, target0, notice) <-
        case (gui, maybeRoot) of
          (Right (Just _), Just root) ->
            let page = R.toAbsolutePath root (R.Relative ("elm-stuff" FP.</> "firmiana-gui" FP.</> "index.html")) in
            return (Just (Page page True True), Just Wasm.TargetWasm, Nothing)
          -- WIN-A (RW7): --target=win64 writes NAME.exe
          _ | Right _ <- gui, Win64.isWindows target1, Just (Exe exe shown) <- maybeOutput1 -> return (Just (Exe (Win64.exeName exe) shown), target1, Nothing)
          _ -> pageOutput paths debug maybeOutput1 target1
      -- W2: --output=NAME.wasm or NAME.mjs implies --target=wasm
      let target = Wasm.impliedTarget target0 (case maybeOutput of { Just (Exe exe _) -> Just exe; _ -> Nothing })
          flags = flags1 { _output = maybeOutput, _target = target }
      -- DX0: no C compiler is reported before anything is built
      -- W0: --target=wasm needs --output=NAME.wasm (and the reverse), and a usable wasi-sdk (Wasm.precheck)
      -- WEB-misc: --debug with --output=NAME.c is refused (for an executable, .wasm and .mjs it is -O0 -g, DX0)
      let exeOut = case maybeOutput of { Just (Exe exe shown) -> Just (exe, shown); Just (Page html _ _) -> Just (FP.replaceExtension html "mjs", True); _ -> Nothing }
      ccProblem <- case (Wasm.checkOutput target exeOut, maybeOutput) of
                     (Just problem, _) -> return (Just problem)
                     _ | Just problem <- DevMode.refusal dev optimize debug -> return (Just problem)     -- DEV-1
                       | dev && Maybe.isJust maybeOutput1 && not (nativeOutput (target == Just Wasm.TargetWasm) maybeOutput) -> return (Just DevMode.notFor)
                     (Nothing, Just (FmnC cOut)) | debug -> return (Just (debugCProblem cOut))
                     -- R4b: a native .gui needs the C compiler, not the wasi-sdk
                     (Nothing, Just (Page _ _ _))
                       | Right (Just plan) <- gui, Just _ <- GuiApp.nativeDir plan ->
                           fmap (GuiApp.noCompilerProblem (GuiApp._out plan)) <$>     -- GUI-R4f: names --target=wasm
                             if GuiApp._win plan then Win64.precheck ccFlag else Native.precheck ccFlag (GuiApp._out plan)
                       | otherwise -> Wasm.precheck
                     (Nothing, Just (Exe exe _)) | target == Just Wasm.TargetWasm -> Wasm.precheck
                                                 | Win64.isWindows target -> Win64.precheck ccFlag
                                                 | DevMode.chosen dev optimize debug True -> DevMode.compiler ccFlag False False >>= \cc -> Native.precheck cc exe
                                                 | otherwise -> Native.precheck ccFlag exe
                     _ -> return Nothing
      again <- Reporting.attemptWithStyle style Exit.makeToReport $
        case (either Just (const ccProblem) gui, maybeRoot) of
          (Just problem, _) -> return $ Left $ Exit.MakeFirmiana [problem]
          (Nothing, Just root) -> runHelp root paths style (either (const Nothing) id gui) flags >>= settled style     -- the root's lock is free here
          (Nothing, Nothing) -> return $ Left $ Exit.MakeNoOutline
      -- WEB-html: a Cli.program found by a JavaScript build without --output is built again as its executable; else the notice
      -- of a JavaScript index.html made for want of a wasi-sdk
      case again of
        Left refused -> return (Just refused)
        Right (Just exe) -> runOnce paths flags1 { _output = Just (Exe exe True) }
        Right Nothing -> mapM_ (\line -> hFlush stdout >> hPutStrLn stderr line) (Maybe.maybeToList notice ++ debugNotice) >> return Nothing     -- SMALL-1: a pipe: "Success!" stays first
          where debugNotice = [ WebHtml.debugScriptNotice | debug, target1 == Just Wasm.TargetWasm, Maybe.isNothing report, Just (Html _) <- [maybeOutput1] ]     -- INTEG-43


-- | WEB-html: `--output=NAME.html --target=wasm` is a page over the reactor, except with --debug (rev 273: JS with Elm's Debugger,
-- so the target is dropped); without --output, WebHtml.defaultOutput decides between the WASM page and Elm's JavaScript (and the
-- notice to print after the build); main's type decides after the build whether it is a Cli executable instead (resolveOutput)
pageOutput :: [FilePath] -> Bool -> Maybe Output -> Maybe Wasm.Target -> IO (Maybe Output, Maybe Wasm.Target, Maybe String)
pageOutput paths debug maybeOutput target =
  case maybeOutput of
    Just (Html html) | target == Just Wasm.TargetWasm ->
      return (if debug then (maybeOutput, Nothing, Nothing) else (Just (Page html False True), target, Nothing))
    Nothing | not (null paths) ->
      do  let wasmFlag = case target of { Just Wasm.TargetWasm -> Just True; Just _ -> Just False; Nothing -> Nothing }
          choice <- WebHtml.defaultOutput paths debug wasmFlag (Maybe.isNothing <$> Wasm.precheck)
          case choice of
            WebHtml.DefaultJs notice -> return (Nothing, target, notice)
            -- INTEG-43: with --debug only for --target=wasm; the notice is printed beside the page (runLocked): a Cli.program gets none
            WebHtml.DefaultPage -> return (Just (Page "index.html" True (wasmFlag == Just True)), Just Wasm.TargetWasm, Nothing)
    _ -> return (maybeOutput, target, Nothing)


-- | WEB-html: after the build, main's type (Generate.rootMains, WebHtml.isCliMain) decides what `make` without --output gives: a
-- Cli.program its executable (on the WASM page's build: at once, native unless --target=wasm was given; after a JavaScript build:
-- the executable as a result and nothing written now), else the page chosen before. A page asked for explicitly may not be a Cli.program.
-- The result: the output, whether it is built for WASM, and the executable to build in a second run.
resolveOutput :: R.Stuff -> Build.Artifacts -> [FilePath] -> Maybe GuiApp.Plan -> Maybe Output -> Bool -> Bool -> Task (Maybe Output, Bool, Maybe FilePath)
resolveOutput stuff artifacts paths gui maybeOutput wasm windows =
  case maybeOutput of
    Just (Page html embedded asked) ->
      do  cli <- anyCli
          case (cli, embedded) of
            ([], _) -> return (maybeOutput, wasm, Nothing)
            (_, False) -> failWith [WebHtml.cliPageProblem html]
            (_, True) | Just plan <- gui -> failWith [GuiApp.cliProblem (GuiApp._out plan)]
            (_, True) -> do { exe <- executable asked; return (Just (Exe exe True), asked, Nothing) }
    Nothing ->
      do  mains <- Task.mapError Exit.MakeBadGenerate (Generate.rootMains stuff artifacts)
          case (Map.size mains, filter (WebHtml.isCliMain . snd) (Map.toList mains)) of
            (_, []) | windows && not (null paths) -> failWith [Win64.noOutputProblem]     -- WIN-A: not a JavaScript page
            (_, []) -> return (maybeOutput, wasm, Nothing)
            (1, _) -> do { exe <- executable False; return (Just DevNull, wasm, Just exe) }
            (_, clis) -> failWith [WebHtml.severalCliProblem [Module.toChars (ModuleName._module m) | (m, _) <- clis]]
    _ -> return (maybeOutput, wasm, Nothing)
  where
    anyCli = filter WebHtml.isCliMain . Map.elems <$> Task.mapError Exit.MakeBadGenerate (Generate.rootMains stuff artifacts)
    executable asked =
      case paths of
        [entry] -> Task.io (WebHtml.cliExe entry asked windows) >>= either (\problem -> failWith [problem]) return
        _ -> failWith [WebHtml.severalCliProblem paths]


-- | the packages that the project's modules may import
directPackages :: R.Root -> IO [String]
directPackages root =
  do  outline <- Outline.read root
      return $
        case outline of
          Right (Outline.App (Outline.AppOutline _ _ direct _ _ _)) -> map Pkg.toChars (Map.keys direct)
          Right (Outline.Pkg (Outline.PkgOutline _ _ _ _ _ direct _ _)) -> map Pkg.toChars (Map.keys direct)
          Left _ -> []


-- WEB-misc: the Elm Debugger is a JavaScript program; the generated C has no debug mode
debugCProblem :: FilePath -> String
debugCProblem cOut =
  "@@ DEBUG WITH C OUTPUT\n"
  ++ "--debug adds the Elm Debugger, which exists only for JavaScript and HTML output (--output=NAME.js or NAME.html).\n"
  ++ "The C output (" ++ cOut ++ ") has no debug mode. Remove --debug, or build an executable, which --debug compiles\n"
  ++ "with -O0 -g:\n"
  ++ "\n"
  ++ "    fmn make src/Main.fmn --debug --output=main"


runHelp :: R.Root -> [FilePath] -> Reporting.Style -> Maybe GuiApp.Plan -> Flags -> IO (Either Exit.Make (Maybe FilePath))
runHelp root paths style gui flags@(Flags _ _ maybeOutput _ _ _ _ _ _ _ _ _ _ _ _) =
  -- Firmiana (G43): the setting and the stuff directory of a build that may use a core package are decided before the root is locked
  do  let elmJsonPath = R.elm_json root   -- FFI-a2: elm.json or firmiana.json
      setting <- CorePackages.readSetting elmJsonPath
      Flags.setCorePackages setting
      mentioned <- CorePackages.mentionsCorePackage elmJsonPath
      case maybeOutput of
        Just (Mono _) | setting && mentioned -> Flags.setStuffSuffix "-firmiana-core"
        Just (FmnC _) | setting && mentioned -> Flags.setStuffSuffix "-firmiana-core"
        Just (Exe _ _) | setting && mentioned -> Flags.setStuffSuffix "-firmiana-core"
        Just (Page _ _ _) | setting && mentioned -> Flags.setStuffSuffix "-firmiana-core"
        _ -> return ()
      result <- runLocked root paths style gui flags
      Timings.report
      return result


-- | the result: the executable to build in a second run (resolveOutput), if any
runLocked :: R.Root -> [FilePath] -> Reporting.Style -> Maybe GuiApp.Plan -> Flags -> IO (Either Exit.Make (Maybe FilePath))
runLocked root paths style gui (Flags debug optimize maybeOutput0 _ maybeDocs rcFlag noRcFlag ccFlag0 targetFlag _ domRecover offlineFlag lockedFlag small devFlag) =
  let wasm0 = targetFlag == Just Wasm.TargetWasm in
  let rcMode = not noRcFlag && (rcFlag || rcDefault) in
  R.withRootLock root $ \writer stuff ->
  Task.run $
  do  desiredMode <- getMode debug optimize
      Task.io Timings.start
      case maybeOutput0 of
        Just (Types _) -> Task.io (Flags.setTypedOutput True >> Flags.setTypesText True)
        Just (Mono _)  -> Task.io (Flags.setTypedOutput True >> Flags.setTypesText True >> Flags.setKeepModules True)
        Just (FmnC _)  -> Task.io (Flags.setTypedOutput True >> Flags.setKeepModules True)
        Just (Exe _ _) -> Task.io (Flags.setTypedOutput True >> Flags.setKeepModules True)
        Just (Page _ _ _) -> Task.io (Flags.setTypedOutput True >> Flags.setKeepModules True)
        _              -> return ()
      -- Firmiana (FIX2): the overlay is written, and its directory made known (Flags.setExtraSrcDir), before the dependencies are built, so
      -- that a package that imports the core `Vector` finds it (Details.crawlModule)
      -- (PKG-FMN) `make` without files builds the exposed modules of a package: one with .fmn modules needs the overlay too
      needsOverlay <- if null paths then Task.io (FmnPackage.isProject root) else return True
      overlayPaths <-
        case (needsOverlay, maybeOutput0) of
          (True, Just (Mono _)) -> Task.io (writeOverlay root)
          (True, Just (FmnC _)) -> Task.io (writeOverlay root)
          (True, Just (Exe _ _)) -> Task.io (writeOverlay root)
          (True, Just (Page _ _ _)) -> Task.io (writeOverlay root)
          -- T1a-2, JS-a: a build to JavaScript gets the overlays that have JavaScript kernels (Firmiana.JsOverlay)
          (True, _) -> Task.io (writeJsOverlays root)
          _ -> return []
      -- REG-R1: the git packages of firmiana.lock in the cache, checked, before the details (which are kept while elm.json is unchanged)
      Task.eio Exit.MakeGit (GitCommands.prepareMake root stuff offlineFlag lockedFlag)
      details <- Task.eio Exit.MakeBadDetails (Details.load writer style root stuff)
      -- GUI-R1: the app's gui.json, read once the manifest is known to be good and before the program is compiled
      guiApp <- case gui of
                  Nothing -> return Nothing
                  Just plan -> Task.io (GuiApp.readGuiJson root) >>= either (\problem -> failWith [problem]) (\json -> return (Just (plan, json)))
      case paths of
        [] ->
          do  exposed <- getExposed details
              buildExposed writer style root stuff details maybeDocs exposed
              return Nothing

        p:ps ->
          do  -- Firmiana: the elm/core overlay is an extra root module of the `.c` and `.mono` builds (written above)
              -- COMPAT-2 (#2256): in a package the C overlay does not build (it imports `Vector`), and no program comes of a package
              let extraRoots = if Refusals.isPackage details && generatesProgram maybeOutput0 then [] else overlayPaths
              artifacts <- buildPaths writer style root stuff details (NE.List p (ps ++ extraRoots))
              Task.io (Timings.lap "front end, wall (load, check, compile modules)" ())
              -- COMPAT-2: no program from a package (#2256), and no Debug with --optimize on any output (#2163, #2324)
              mapM_ (\problem -> failWith [problem]) (Refusals.packageProgram details (generatesProgram maybeOutput0) (getMains artifacts))
              case desiredMode of
                Prod -> Task.mapError Exit.MakeBadGenerate (Generate.optimizeCheck stuff details artifacts)
                _ -> return ()
              -- WEB-html: main's type decides the output of `make` without --output (a Cli.program: its executable)
              (maybeOutput, wasm, again) <- resolveOutput stuff artifacts paths gui maybeOutput0 wasm0 (Win64.isWindows targetFlag)
              -- DEV-1: the one setting of a development build, before the program goes through the passes (Firmiana.DevBuild)
              if devFlag && Maybe.isNothing again && not (nativeOutput wasm maybeOutput) then failWith [DevMode.notFor] else return ()
              let dev = DevMode.chosen devFlag optimize debug (case maybeOutput of { Just (Exe _ _) -> not wasm; _ -> False })
              Task.io (DevBuild.set dev)
              case maybeOutput of
                Nothing ->
                  case getMains artifacts of
                    [] ->
                      return ()

                    [name] ->
                      do  builder <- toBuilder domRecover stuff details desiredMode artifacts
                          generate writer style "index.html" (Html.sandwich name builder) (NE.List name [])
                          Task.io (Threads.noteJs style "index.html")     -- T1c-4

                    name:names ->
                      do  builder <- toBuilder domRecover stuff details desiredMode artifacts
                          generate writer style "elm.js" builder (NE.List name names)
                          Task.io (Threads.noteJs style "elm.js")

                Just DevNull ->
                  return ()

                Just (JS target) ->
                  case getNoMains artifacts of
                    [] ->
                      do  builder <- toBuilder domRecover stuff details desiredMode artifacts
                          generate writer style target builder (Build.getRootNames artifacts)
                          Task.io (Threads.noteJs style target)

                    name:names ->
                      Task.throw (Exit.MakeNonMainFilesIntoJavaScript name names)

                Just (Types target) ->
                  do  builder <- Task.io (Generate.typeDumps stuff artifacts)
                      generate writer style target builder (Build.getRootNames artifacts)

                Just (Mono target) ->
                  -- Firmiana stage (iii) slice 0: the clone table and marks; the type dump is written beside it
                  do  typesBuilder <- Task.io (Generate.typeDumps stuff artifacts)
                      Task.io (Dir.createDirectoryIfMissing True (FP.takeDirectory target))
                      Task.io (File.writeBuilder writer (FP.replaceExtension target ".types") typesBuilder)
                      facts <- Task.io Facts.takeAll
                      mods <- Task.io Modules.takeAll
                      let program = if null mods then Nothing else Spec.specialize (map Module.toChars (NE.toList (Build.getRootNames artifacts))) mods (Marks.computeWith (MonoMembers.exactRoots mods) facts)
                      generate writer style target (B.stringUtf8 (unlines (Print.renderProgram facts program))) (Build.getRootNames artifacts)

                Just out | Just (target, maybeExe) <- cOutput root out ->
                  -- Firmiana stage (iii): specialize, then generate C (DX0: and for an executable, run the C compiler on it)
                  do  let rootNames = Build.getRootNames artifacts
                      Task.io (Timings.settle (length (concatMap Module.toChars (NE.toList rootNames))))
                      facts <- Task.io Facts.takeAll
                      mods <- Task.io Modules.takeAll
                      -- FFI-CHECK: the user's externs, for the compile of the shims; settled here, so that they do not keep the modules
                      let externs = ExternCheck.declared mods
                      Task.io (Timings.settle (ExternCheck.size externs))
                      case Spec.specialize (map Module.toChars (NE.toList rootNames)) mods (Marks.computeWith (MonoMembers.exactRoots mods) facts) of
                        Nothing -> failWith ["no `main` in the project"]
                        Just (Left errs) -> failWith errs
                        -- DESTRUCT-poly: every local variable is used at the class it is bound at (Firmiana.Mono.ReprCheck)
                        Just (Right program) | errs@(_ : _) <- ReprCheck.reprCheck program -> failWith errs
                        Just (Right program0) -> do
                          Task.io (Timings.pass "specialize (mono) and repr check" (Timings.program program0))
                          -- E2: the order of the effect managers of Elm's JS output (only programs that may have managers load the objects), and COMPAT-2 (#1450):
                          -- two ports of one name, which Elm's JavaScript refuses at start. Both are used behind the passes; they are taken here (CS-3), the last
                          -- use of the objects of the modules
                          managerOrder <- if ManagerTable.mayHaveManagers program0 then Task.mapError Exit.MakeBadGenerate (Generate.managerOrder stuff details artifacts) else return []
                          Task.io (Timings.settle (length (show managerOrder)))
                          duplicatePorts <- case Ports.duplicateNames managerOrder of
                                              [] -> return Nothing
                                              names -> Just <$> Task.mapError Exit.MakeBadGenerate (Generate.duplicatePortProblem stuff details artifacts names)
                          -- H22-2: the compile time evaluator; each value it finishes becomes its residual (Firmiana.Mono.Cte; FIRMIANA_NO_CTE=1 off,
                          -- FIRMIANA_CTE_VERIFY=1 keeps the original initialisers, FIRMIANA_CTE_STATS=1 prints every value and decision on stderr)
                          program <- Task.io (Cte.ctePass program0)
                          Task.io (Timings.pass "compile time evaluation" (Timings.program program))
                          -- GUI-R3c: a .gui app asks only for services that "allow" lists (Firmiana.Mono.GuiAllow; the program is specialised, so
                          -- it has the clones that main reaches, dependencies too)
                          case guiApp of
                            Nothing -> return ()
                            Just (_, json) ->
                              do  allow <- Task.io (GuiApp.allowOf json)
                                  let calls = GuiAllow.hostCalls program
                                  Task.io (mapM_ (Reporting.note style . GuiAllow.computedNote) (GuiAllow.hcComputed calls))
                                  case GuiAllow.missing allow calls of
                                    [] -> return ()
                                    lacks -> failWith [GuiAllow.notAllowedProblem (R.manifestName root) allow lacks]
                          -- with `--rc`: the Rc pass, then its independent checker, then the generator with counts
                          -- FIRMIANA_RC_MUTATE=n (tests of the checker): remove the n-th dup/drop the pass inserted, then check
                          mutation <- Task.io (System.Environment.lookupEnv "FIRMIANA_RC_MUTATE")
                          -- CHECK-FALLBACK: a run without a refused pass plants the fault again with FMN_KEEP_FAULTS=1, where there still is such a site
                          child <- Task.io CheckFallback.isChild
                          let ifThere fault prog = case fault prog of { Left _ | child -> Right prog; planted -> planted }
                          -- "rN": only the S4 sites (drop specializations, tokens, reuses)
                          let mutated prog = case mutation of
                                               Just ('r' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no reset or reuse number " ++ show k]) Right (Rc.rcMutate True k prog)
                                               Just ('s' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no S6 site number " ++ show k]) Right (Rc.rcMutateS6 k prog)
                                               -- "vN" (R2b 2): the dup that keeps the root of a borrowed view alive across an owned argument (Rc.rcMutateView)
                                               Just ('v' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no view root number " ++ show k]) Right (Rc.rcMutateView k prog)
                                               -- "uN" (R2b 3): two leaf ranges of an unpack swapped (Rc.rcMutateUnpack)
                                               Just ('u' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no unpack swap number " ++ show k]) Right (Rc.rcMutateUnpack k prog)
                                               -- "dN" (PERF-borrow): the owner of a lent view is dropped before the call (Rc.rcMutateDrop)
                                               Just ('d' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no lent view number " ++ show k]) Right (Rc.rcMutateDrop k prog)
                                               -- "bN" (STR-4): a wrong `++` that consumes an operand (Rc.rcMutateGrow)
                                               Just ('b' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no string growth fault number " ++ show k]) Right (Rc.rcMutateGrow k prog)
                                               -- "eN" (STR-4 slice 3): the ownership of a parameter that such a `++` takes (Rc.rcMutateGrowOwn)
                                               Just ('e' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no string owner fault number " ++ show k]) Right (Rc.rcMutateGrowOwn k prog)
                                               -- "wN" (CLO-RET 2): the faults in the closures that return slots (Firmiana.Mono.UnboxClosureCheck.slotsMutate)
                                               Just ('w' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no closure slots fault number " ++ show k]) Right (UnboxClosureCheck.slotsMutate k prog)
                                               -- "nN" (REUSE-2 2a): the faults in the specializations of nested patterns (Rc.rcMutateTree)
                                               Just ('n' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no tree fault number " ++ show k]) Right (Rc.rcMutateTree k prog)
                                               -- "qN" (READ-ORDER): a moved read back behind the use that consumes the value (ReadOrderFault.rcMutateRead);
                                               -- "oN", the faults in the moved reads themselves, are made where they are moved (Rc.rcProgramStatsWith)
                                               Just ('q' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no moved read number " ++ show k]) Right (ReadOrderFault.rcMutateRead k prog)
                                               -- "iN" (REUSE-2 2c): two field indices of one cell swapped in a drop specialization (Rc.rcMutateIndex)
                                               Just ('i' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no field index fault number " ++ show k]) Right (Rc.rcMutateIndex k prog)
                                               -- "kN", "cN" (REUSE-2 2c): a wrong keep list of a reuse (Rc.rcMutateKeep)
                                               Just ('k' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no kept field fault number " ++ show k]) Right (Rc.rcMutateKeep False k prog)
                                               Just ('c' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no kept field fault number " ++ show k]) Right (Rc.rcMutateKeep True k prog)
                                               -- "lN" (REUSE-2 2e): a late specialization in the wrong arm (Rc.rcMutateLate)
                                               Just ('l' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no late arm fault number " ++ show k]) Right (Rc.rcMutateLate k prog)
                                               -- "fN" (REUSE-2 2f): a reuse token that goes to a callee (Rc.rcMutateToken)
                                               Just ('f' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no passed token fault number " ++ show k]) Right (Rc.rcMutateToken k prog)
                                               -- "aN" (VEC-REC): a wrong take of a vector's or an array's element (Rc.rcMutateTake)
                                               Just ('a' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no take fault number " ++ show k]) Right (Rc.rcMutateTake k prog)
                                               -- "jN" (INLINE-1): a count taken from a variable that only names a top level value (Rc.rcMutateConst)
                                               Just ('j' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no constant fault number " ++ show k]) Right (Rc.rcMutateConst k prog)
                                               -- "pN" (E1p): the faults at the split sites (Rc.rcMutateSplit)
                                               Just ('p' : digits) | Just k <- readMaybeInt digits ->
                                                 maybe (Left ["FIRMIANA_RC_MUTATE: there is no split fault number " ++ show k]) Right (Rc.rcMutateSplit k prog)
                                               _ -> case mutation >>= readMaybeInt of
                                                      Nothing -> Right prog
                                                      Just k -> maybe (Left ["FIRMIANA_RC_MUTATE: there is no dup or drop number " ++ show k]) Right (Rc.rcMutate False k prog)
                          -- FIRMIANA_RC_DUMP=text (debugging): print the counted clones whose definition name contains the text, before the check
                          dumpText <- Task.io (System.Environment.lookupEnv "FIRMIANA_RC_DUMP")
                          -- CS-3 (memory): each pass is evaluated when it ends (Timings.pass), and its statistics and dumps are taken there, so that of all the
                          -- programs between the passes only the last one is alive
                          -- ERASE-1: FIRMIANA_ERASE_STATS=1 prints the types with one constructor of one argument, held as it or boxed (Firmiana.Mono.Erase)
                          eraseStatsOn <- Task.io (System.Environment.lookupEnv "FIRMIANA_ERASE_STATS")
                          case eraseStatsOn of
                            Just "1" -> Task.io (mapM_ (hPutStrLn stderr . ("FIRMIANA_ERASE_STATS: " ++)) (Erase.eraseStats (Mono.mpUnions program)))
                            _ -> return ()
                          twinStatsOn <- Task.io (System.Environment.lookupEnv "FIRMIANA_TWIN_STATS")
                          case twinStatsOn of
                            Just "1" | rcMode -> Task.io (hPutStrLn stderr ("FIRMIANA_TWIN_STATS: (twins, twins that build a cell of their closure's size class) = " ++ show (Twin.twinStats (Twin.twinProgram (Inline.inlineProgram program)))))
                            _ -> return ()
                          knownStatsOn <- Task.io (System.Environment.lookupEnv "FIRMIANA_KNOWN_STATS")
                          let countersOn = rcMode && knownStatsOn == Just "1"
                          -- S7: constructor values made by a small known function and matched at once are not built (counted builds only)
                          -- K4: a loop over an `if`/`case` of known functions is unswitched (Firmiana.Mono.KnownAlt; FIRMIANA_NO_K4=1 off), counted builds only
                          let (alted, altCounters) = if rcMode then KnownAlt.knownAltProgram program else (program, [])
                          Task.io (Timings.pass "known alternatives" (Timings.program alted))
                          altCounted <- Task.io (Timings.counts countersOn altCounters)
                          let unswitched = maybe False (> 0) (lookup "k4-sites" altCounters)
                          Task.io (Timings.settle unswitched)
                          -- ITER-e: the List rewrite table (Firmiana.Mono.ListFuse; FIRMIANA_NO_LISTFUSE=1 off), before Known, counted builds only
                          let (fused, listFused) = ListFuse.listFuseStats alted
                          Task.io (Timings.pass "list fusion" (Timings.program fused))
                          listFuseStats <- Task.io (System.Environment.lookupEnv "FIRMIANA_LISTFUSE_STATS")
                          case listFuseStats of
                            Just "1" | rcMode -> Task.io (hPutStrLn stderr ("FIRMIANA_LISTFUSE_STATS: " ++ show listFused))
                            _ -> return ()
                          -- CLO-RET 4: `Maybe.andThen f (g x)` and its like as a `case` on the call (Firmiana.Mono.InlineMatch; FIRMIANA_NO_INLINEMATCH=1 off)
                          let (matched, matchCounters) = InlineMatch.inlineMatches fused
                          Task.io (Timings.pass "inline match" (Timings.program matched))
                          matchCounted <- Task.io (Timings.counts countersOn matchCounters)
                          let (knownResult, knownCounters) = Known.knownRun matched
                          Task.io (Timings.pass "known functions" (either (const ()) Timings.program knownResult))
                          -- CHECK-FALLBACK: Known went on without its result (its own closed check): said, or an error with FMN_STRICT_CHECKS=1
                          let knownFell = rcMode && lookup "closed-check-fallback" knownCounters == Just 1
                          Task.io (Timings.settle knownFell)
                          unclosed <- if knownFell then Task.io CheckFallback.knownFell else return []
                          if null unclosed then return () else failWith unclosed
                          knownCounted <- Task.io (Timings.counts countersOn knownCounters)
                          -- FIRMIANA_KNOWN_DUMP=text (debugging): print the clones of Known's output whose definition name contains the text
                          knownDump <- Task.io (System.Environment.lookupEnv "FIRMIANA_KNOWN_DUMP")
                          case (knownDump, knownResult) of
                            (Just pat, Right kp) | rcMode ->
                              Task.io (mapM_ (hPutStrLn stderr) (concat [ Print.renderClone Map.empty d | d <- Mono.mpClones kp, pat `List.isInfixOf` Mono.mdName d ]))
                            _ -> return ()
                          -- FIRMIANA_INLINE_DUMP=text (debugging): the clones before the Unbox pass
                          inlineDump <- Task.io (System.Environment.lookupEnv "FIRMIANA_INLINE_DUMP")
                          case (inlineDump, knownResult) of
                            (Just pat, Right kp) | rcMode ->
                              Task.io (mapM_ (hPutStrLn stderr) (concat [ Print.renderClone Map.empty d | d <- Mono.mpClones (Inline.inlineProgram kp), pat `List.isInfixOf` Mono.mdName d ]))
                            _ -> return ()
                          -- H16 W7a (rule 2): unboxed results of Known clones, between Inline and Twin; `base` = the first clone id Known can hand out
                          let unboxBase = 1 + maximum (0 : [ n | d <- Mono.mpClones fused, let Mono.CloneId n = Mono.mdClone d ])
                          Task.io (Timings.settle unboxBase)
                          -- ITER-b: the state of a fused Iter loop unboxed (Firmiana.Mono.IterState), between Inline and Unbox
                          -- PERF-recabi: the same rule for the loops outside module Iter (Firmiana.Mono.RecAbi; FIRMIANA_NO_RECABI=1 off)
                          let recAbi (p0, st0) = let (p1, st1) = RecAbi.recAbiProgram unboxBase p0 in (p1, st0 ++ st1)
                          let inlinedResult = fmap Inline.inlineProgram knownResult
                          Task.io (Timings.pass "inline" (either (const ()) Timings.program inlinedResult))
                          let iterStated = fmap (recAbi . IterState.iterStateProgram unboxBase) inlinedResult
                          Task.io (Timings.pass "loop state unboxing" (either (const ()) (Timings.program . fst) iterStated))
                          iterCounted <- Task.io (Timings.counts countersOn (either (const []) snd iterStated))
                          let unboxed = case iterStated of
                                          Right (inlined, _) -> let ur = Unbox.unboxProgram unboxBase inlined
                                                         in if null (Unbox.urErrors ur) then Right ur else Left (Unbox.urErrors ur)
                                          Left errs0 -> Left errs0
                          unboxStatsOn <- Task.io (System.Environment.lookupEnv "FIRMIANA_UNBOX_STATS")
                          Task.io (Timings.pass "unbox" (either (const ()) (Timings.program . Unbox.urProgram) unboxed))
                          case (unboxStatsOn, unboxed) of
                            (Just "1", Right ur) | rcMode -> Task.io (mapM_ (hPutStrLn stderr) (Unbox.urStats ur))
                            _ -> return ()
                          -- FIRMIANA_UNBOX_DUMP=text (debugging): the clones after the Unbox pass
                          unboxDump <- Task.io (System.Environment.lookupEnv "FIRMIANA_UNBOX_DUMP")
                          case (unboxDump, unboxed) of
                            (Just pat, Right ur) | rcMode ->
                              Task.io (mapM_ (hPutStrLn stderr) (concat [ Print.renderClone Map.empty d | d <- Mono.mpClones (Unbox.urProgram ur), pat `List.isInfixOf` Mono.mdName d ]))
                            _ -> return ()
                          -- LIFT-const: closed constant expressions of function bodies become top level values (Firmiana.Mono.LiftConst; FIRMIANA_NO_LIFT=1 off),
                          -- after Unbox and before Twin and Rc; with --no-rc on the specializer's output
                          -- COMPAT-FIX2: then the initialisers that are too large for one C function are divided (Firmiana.Mono.InitSplit)
                          let liftInits prog = let (lp, report) = LiftConst.liftRun prog in (InitSplit.splitInits lp, report)
                          let liftedRc = fmap (liftInits . Unbox.urProgram) unboxed
                          let liftedNoRc = if rcMode then Left () else Right (liftInits program)
                          Task.io (Timings.pass "lift constants" (if rcMode then either (const ()) (Timings.program . fst) liftedRc else either id (Timings.program . fst) liftedNoRc))
                          liftStatsOn <- Task.io (System.Environment.lookupEnv "FIRMIANA_LIFT_STATS")
                          case liftStatsOn of
                            Just "1" -> Task.io (mapM_ (hPutStrLn stderr . ("FIRMIANA_LIFT_STATS: " ++)) (if rcMode then either (const []) snd liftedRc else either (const []) snd liftedNoRc))
                            _ -> return ()
                          let readFault = case mutation of { Just ('o' : digits) -> readMaybeInt digits; _ -> Nothing }
                          let twinned = fmap (\(lp, _) -> ModelUnpack.unpackModel (Twin.twinProgram lp)) liftedRc
                          Task.io (Timings.pass "twins and model unpacking" (if rcMode then either (const ()) Timings.program twinned else ()))
                          rcRun <- case twinned of
                                     Right tp | rcMode -> do { result <- Task.io (Rc.rcProgramStatsWith readFault tp)
                                                             ; case result of
                                                                 (Left (msg : _), _) | child, "FIRMIANA_RC_MUTATE: " `List.isPrefixOf` msg -> Right <$> Task.io (Rc.rcProgramStatsWith Nothing tp)
                                                                 _ -> return (Right result) }
                                     Left errs | rcMode -> return (Left errs)
                                     _ -> return (Left [])
                          Task.io (Timings.pass "RC insertion with reuse" (if rcMode then either (const ()) (either (const ()) Timings.program . fst) rcRun else ()))
                          -- E1p: FIRMIANA_SPLIT_STATS=1 prints the leaf splits per clone (Firmiana.Mono.LeafSplit)
                          case rcRun of
                            Right (_, splits) | rcMode, LeafSplit.splitStatsOn ->
                              Task.io (mapM_ (\(Mono.CloneId c, name, k) -> hPutStrLn stderr ("FIRMIANA_SPLIT_STATS: c" ++ show c ++ " " ++ name ++ " " ++ show k)) splits)
                            _ -> return ()
                          -- HOIST-1: the uniqueness test lifted out of loops (Firmiana.Mono.Hoist; FIRMIANA_NO_HOIST=1 turns it off), checked by RcCheck;
                          -- FIRMIANA_RC_MUTATE=hN: the n-th fault of its claims (Firmiana.Mono.HoistCheck.hoistMutate), which the checker must reject
                          let hoistFault prog = case mutation of
                                                  Just ('h' : digits) | Just k <- readMaybeInt digits ->
                                                    maybe (Left ["FIRMIANA_RC_MUTATE: there is no hoist fault number " ++ show k]) Right (HoistCheck.hoistMutate k prog)
                                                  _ -> Right prog
                          -- REUSE-2 2f: reuse tokens that go to a callee (Firmiana.Mono.Rc.TokenCall; FIRMIANA_NO_REUSE_CALL=1 off, FIRMIANA_TOKEN_STATS=1 the copies)
                          let tokened = rcRun >>= \(r, _) -> fmap Rc.tokenCallProgram r
                          tokenStatsOn <- Task.io (System.Environment.lookupEnv "FIRMIANA_TOKEN_STATS")
                          case (tokenStatsOn, tokened) of
                            (Just "1", Right (_, copies)) | rcMode -> Task.io (mapM_ (hPutStrLn stderr . ("FIRMIANA_TOKEN_STATS: " ++)) copies)
                            _ -> return ()
                          Task.io (Timings.pass "reuse tokens to callees" (if rcMode then either (const ()) (Timings.program . fst) tokened else ()))
                          let hoisted = tokened >>= ifThere mutated . fst >>= ifThere hoistFault . Hoist.hoistProgram
                          Task.io (Timings.pass "hoisting" (if rcMode then either (const ()) Timings.program hoisted else ()))
                          -- RANGE-3: the bounds tests of loops over a range, made once (Firmiana.Mono.RangeGuard; FIRMIANA_NO_RANGEGUARD=1 off);
                          -- FIRMIANA_RC_MUTATE=gN: the n-th fault of its claims (RangeGuardCheck.rangeMutate), which the checker must reject
                          let rangeFault prog = case mutation of
                                                  Just ('g' : digits) | Just k <- readMaybeInt digits ->
                                                    maybe (Left ["FIRMIANA_RC_MUTATE: there is no range guard fault number " ++ show k]) Right (RangeGuardCheck.rangeMutate k prog)
                                                  _ -> Right prog
                          let guarded = fmap (RangeGuard.rangeGuardProgram unswitched) hoisted
                          Task.io (Timings.pass "range guards" (if rcMode then either (const ()) (Timings.program . fst) guarded else ()))
                          guardCounted <- Task.io (Timings.counts countersOn (either (const []) snd guarded))
                          -- PT-1: the same for the plain tail loops (Firmiana.Mono.StrideGuard; FIRMIANA_NO_STRIDEGUARD=1 off); FIRMIANA_RC_MUTATE=tN: the
                          -- n-th fault of its claims (StrideGuardCheck.strideMutate), which the checker must reject
                          let strideFault prog = case mutation of
                                                   Just ('t' : digits) | Just k <- readMaybeInt digits ->
                                                     maybe (Left ["FIRMIANA_RC_MUTATE: there is no stride guard fault number " ++ show k]) Right (StrideGuardCheck.strideMutate k prog)
                                                   _ -> Right prog
                          let strided = fmap (StrideGuard.strideGuardProgram unswitched) (guarded >>= ifThere rangeFault . fst)
                          let rced = if rcMode then strided >>= ifThere strideFault . fst else either (const (Left [])) (Right . fst) liftedNoRc
                          Task.io (Timings.pass "stride guards" (either (const ()) Timings.program rced))
                          strideCounted <- Task.io (Timings.counts countersOn (either (const []) snd strided))
                          case knownStatsOn of
                            Just "1" | rcMode -> Task.io (hPutStrLn stderr ("FIRMIANA_KNOWN_STATS: " ++ show (altCounted ++ matchCounted ++ knownCounted ++ iterCounted ++ guardCounted ++ strideCounted)))
                            _ -> return ()
                          -- READ-ORDER: FIRMIANA_READORDER_STATS=1 prints the clones with moved reads (Firmiana.Mono.ReadOrder)
                          readStatsOn <- Task.io (System.Environment.lookupEnv "FIRMIANA_READORDER_STATS")
                          case (readStatsOn, rced) of
                            (Just "1", Right prog) | rcMode -> Task.io (mapM_ (hPutStrLn stderr . ("FIRMIANA_READORDER_STATS: " ++)) (ReadOrder.readOrderStats prog))
                            _ -> return ()
                          case (dumpText, rced) of
                            (Just pat, Right prog) ->
                              Task.io (mapM_ (hPutStrLn stderr) (concat [ Print.renderClone Map.empty d | d <- Mono.mpClones prog, pat `List.isInfixOf` Mono.mdName d ]))
                            _ -> return ()
                          faults <- case rced of
                                      Right counted0 | rcMode -> Task.io (RcCheck.rcCheck counted0)
                                      _ -> return []
                          let counted = if null faults then rced else Left faults
                          Task.io (Timings.pass "checkers (RcCheck)" (either (const ()) (const ()) counted))
                          -- H16 W7a: FIRMIANA_UNBOX_CHECK: every matched worker result is taken apart by an unpack, never by a view branch
                          unboxChecked <- case (rcMode && Unbox.unboxCheckOn, counted) of
                                            (True, Right c0) -> do { let { (msgs, nUnpack) = Unbox.checkCounted c0 }
                                                                   ; case unboxStatsOn of { Just "1" -> Task.io (hPutStrLn stderr ("UNBOX unpacked sites " ++ show nUnpack)); _ -> return () }
                                                                   ; return (if null msgs then counted else Left msgs) }
                                            _ -> return counted
                          Task.io (Timings.lap "unbox check" ())
                          case unboxChecked of
                            Left errs -> Task.io (CheckFallback.refuse errs) >> failWith errs     -- CHECK-FALLBACK: Make.run builds it again without the pass
                            Right program' ->
                              do  let managed = ManagerTable.hasManagers program'
                                  let order = if managed then managerOrder else []
                                  case duplicatePorts of
                                    Just problem | managed -> failWith [problem]
                                    _ -> return ()
                                  orderDump <- Task.io (System.Environment.lookupEnv "FIRMIANA_MANAGER_ORDER")
                                  case orderDump of
                                    Just "1" -> Task.io (hPutStrLn stderr ("FIRMIANA_MANAGER_ORDER: " ++ show order))
                                    _ -> return ()
                                  -- T1c-2: a program that reaches Concurrent.spawn is an MT program when it is native (tcc builds it on one
                                  -- thread: fmn_mt_base.h), also as a native .gui (T1c-4: runtime/fmn_mt_rx.h); WASM and the pages stay ST
                                  generated <- Task.io (CGen.generateFor (not wasm || GuiApp.nativeBuild guiApp) order rcMode program')
                                  case generated of
                                    Left errs -> Task.io (CheckFallback.generatorRefused errs) >> failWith errs
                                    -- R4b: a native .gui is the reactor too, with the reactor's limits and its own words for them
                                    -- GUI-R4e: asynchronous extern tasks are allowed there (the GUI host polls fmn_post's wake fd); Console reads are not
                                    Right cText | Just (plan, _) <- guiApp, Just _ <- GuiApp.nativeDir plan, Stdin.bodyUsesStdin (ctDigest cText) -> failWith [GuiApp.nativeUnsupportedProblem (GuiApp._out plan)]
                                    Right cText | wasm, not (GuiApp.nativeBuild guiApp), Just why <- Stdin.wasmRefusal (ctDigest cText) -> failWith [why]     -- FFI-e2; IO-c: Console reads
                                    Right cText | not wasm, Just why <- WebFile.nativeRefusal (ctDigest cText), not (WebHttp.httpUsed (ctDigest cText)) -> failWith [why]     -- WEB-file
                                    Right cText | not wasm, Just why <- WebHttp.nativeRefusal (ctDigest cText) -> failWith [why]     -- WEB-http
                                    -- DIST-3: only `fmn run` builds an executable that is not shown (Run)
                                    Right cText | Exe _ False <- out, entry : _ <- paths, Just why <- Dist.browserRunRefusal entry (ctDigest cText) -> failWith [why]
                                    Right cText ->
                                      do  Task.io (Timings.lap "C generation" (Timings.text (ctDigest cText)))
                                          Task.io (CheckFallback.report style)     -- in a run without a refused pass: the line that names it
                                          -- DEV-1: a development build looks for a fast C compiler
                                          shims <- if dev then Task.io (DevMode.hasShims root) else return False
                                          let onHost = not (Win64.isWindows targetFlag || Win64.isWindows (Win64.hostTarget (windowsOut maybeOutput) Nothing))     -- Win64 finds its own
                                          ccFlag1 <- if dev && onHost then Task.io (DevMode.compiler ccFlag0 (MtSelect.spawnReachable program') shims) else return ccFlag0
                                          Task.io (if dev then Reporting.note style DevMode.note else return ())
                                          Task.io (Threads.noteC style (wasm && not (GuiApp.nativeBuild guiApp)) ccFlag1 (Maybe.isJust maybeExe) program')     -- T1c-4
                                          -- CS-2: the C of a large program is several files (NativeSplit), in a production build of an executable
                                          (ccName, _, _) <- Task.io (Native.resolve ccFlag1)
                                          let divides = Maybe.isJust maybeExe && not wasm && not dev && not (debug && Info.os == "darwin") && Maybe.isNothing guiApp     -- on macOS the debugger reads the object files, which go
                                          parts <- if divides then Task.io (NativeSplit.write writer ccName target cText) else return []
                                          (ccFlag, ccShown) <- if null parts || debug || not onHost then return (ccFlag1, "") else Task.io (NativeChoice.compiler ccFlag1)
                                          Task.io (if null ccShown then return () else Reporting.note style (NativeChoice.note (length parts) ccShown))
                                          case maybeExe of
                                            _ | not (null parts) -> return ()
                                            Nothing -> Task.io (NativeSplit.writeBeside writer target cText) >> generate writer style target (Pieces.builder cText) rootNames
                                            Just _ -> Task.io (Dir.createDirectoryIfMissing True (FP.takeDirectory target) >> File.writeBuilder writer target (Pieces.builder cText))
                                          Task.io (Timings.lap "C writing" ())
                                          -- E3a (D2): the host's header `<Module>_ports.h` beside the C, for a program with ports or flags
                                          let mainName = case rootNames of { NE.List m _ -> Module.toChars m }
                                          case PortsHeader.portsHeader order mainName program' of
                                            Just h -> Task.io (writeFile (PortsHeader.portsHeaderPath target mainName) h)
                                            Nothing -> return ()
                                          -- FFI-a2 (FFI-D8): the "c-ffi" settings: <c>.ffi.json beside the C, the shims compiled (NativeFfi)
                                          -- R4b: a native .gui (the Page output with a gui-native directory) is compiled by the C compiler
                                          let nativeGui = guiApp >>= \(plan, json) -> fmap (\dir -> (plan, json, dir)) (GuiApp.nativeDir plan)
                                          -- GUI-R4h: a native .gui is hardened (NativeHarden: the flags the C compiler takes, on the shims too)
                                          -- WIN-A: a Windows build takes its compiler, flags and recipe from Win64
                                          -- WIN-D3: on Windows also the executable that main's type chose on a page's build (resolveOutput)
                                          let windows = Win64.isWindows targetFlag || maybe False (GuiApp._win . fst) guiApp
                                                        || (not wasm && Win64.isWindows (Win64.hostTarget (windowsOut maybeOutput) Nothing))
                                          (guiCc, harden) <- case nativeGui of
                                                               Nothing -> return (ccFlag, NativeHarden.none)
                                                               Just (plan, _, _)
                                                                 | GuiApp._win plan ->
                                                                     do  found <- Task.io (Win64.guiLink ccFlag target)
                                                                         case found of
                                                                           Left problem -> failWith [problem]
                                                                           Right (cc, flags) -> return (Just cc, flags)
                                                                 | otherwise -> (,) ccFlag <$> Task.io (NativeHarden.flags ccFlag debug (FP.takeDirectory target))
                                          Task.io (NativeHarden.note harden)
                                          let compileShim exe
                                                | windows, Maybe.isJust nativeGui || not wasm = Win64.compileUnit ccFlag (FP.takeDirectory target) exe
                                                | Maybe.isJust nativeGui = \messages args -> Native.compileUnit ccFlag exe messages (NativeHarden._compile harden ++ args)
                                                | wasm = Wasm.compileUnit debug exe
                                                | otherwise = Native.compileUnit ccFlag exe
                                          linked <- Task.io (NativeFfi.prepare root target (fmap (compileShim . fst) maybeExe) debug
                                                              (ShimCheck.locate root details (zip (map Module.toChars (NE.toList rootNames)) paths) (ExternCheck.reached (ctDigest cText) externs)))
                                          link <- either (\problem -> failWith [problem]) return linked
                                          case maybeExe of
                                            Nothing -> return ()
                                            Just (exe, shown) ->
                                              do  let compileExe | wasm = Wasm.compile domRecover debug small (Reporting.note style) mainName
                                                                 | windows = Win64.compile ccFlag debug parts
                                                                 | otherwise = Native.compile ccFlag debug parts
                                                      linkedApp html = if windows then nativeApp html ++ ".exe" else nativeApp html
                                                  let build = case (nativeGui, out) of
                                                                (Just (_, _, dir), Page html _ _) -> HostReactor.compile guiCc debug harden dir target (linkedApp html)
                                                                _ -> compileExe target exe
                                                  compiled <- Task.io (FfiProject.inProject root (\_ -> build (NativeFfi._objects link) (NativeFfi._linkFlags link)))
                                                  Task.io (Timings.lap "C compile" ())
                                                  case compiled of
                                                    Left problem -> failWith [problem]
                                                    Right () | Page html _ _ <- out, Just (plan, json, _) <- nativeGui ->
                                                      -- R4b: the native page, packed by the linked program itself
                                                      do  Task.io (BS.readFile target >>= WebHtml.writeNativePage domRecover html mainName)
                                                          packed <- Task.io (GuiApp.packNative plan (linkedApp html) html json)
                                                          either (\problem -> failWith [problem]) return packed
                                                          Task.io (Reporting.reportGenerate style rootNames (GuiApp._out plan))
                                                          Task.io (noteWindowsName style plan)
                                                    Right () | Page html embedded _ <- out ->
                                                      -- WEB-html: the page around the reactor
                                                      do  Task.io (WebHtml.writePage html mainName exe embedded)
                                                          -- GUI-R1: with --output=NAME.gui the page goes into the app
                                                          written <- case guiApp of
                                                                       Nothing -> return html
                                                                       Just (plan, json) -> Task.io (GuiApp.pack plan html json) >> return (GuiApp._out plan)
                                                          Task.io (Reporting.reportGenerate style rootNames written)
                                                          Task.io (if debug then Reporting.note style WebHtml.debugPageNotice else return ())     -- INTEG-43
                                                          Task.io (maybe (return ()) (noteWindowsName style . fst) guiApp)
                                                    Right () | shown -> Task.io (Reporting.reportGenerate style rootNames exe)
                                                    Right () -> return ()

                Just (C target) ->
                  case getNoMains artifacts of
                    [] ->
                      do  builder <- Task.mapError Exit.MakeBadGenerate (Generate.c stuff details artifacts)
                          generate writer style target builder (Build.getRootNames artifacts)

                    name:names ->
                      Task.throw (Exit.MakeNonMainFilesIntoJavaScript name names)

                Just (Html target) ->
                  do  name <- hasOneMain artifacts
                      builder <- toBuilder domRecover stuff details desiredMode artifacts
                      generate writer style target (Html.sandwich name builder) (NE.List name [])
                      Task.io (Threads.noteJs style target)

                Just _ ->
                  return ()     -- not reached: FmnC and Exe are the C outputs of cOutput above

              return again



-- | DEV-1: C or a native executable (`wasm`: the build is for WebAssembly)
nativeOutput :: Bool -> Maybe Output -> Bool
nativeOutput wasm maybeOutput =
  case maybeOutput of
    Just (FmnC _) -> True
    Just (Exe _ _) -> not wasm
    _ -> False


-- | WIN-A: --output as Win64.outputProblem sees it
windowsOut :: Maybe Output -> Win64.Out
windowsOut maybeOutput =
  case maybeOutput of
    Nothing -> Win64.OutNone
    Just (Exe name _) -> Win64.OutExe name
    Just (Gui name) -> Win64.OutGui name
    Just DevNull -> Win64.OutNull
    Just _ -> Win64.OutOther


-- | WIN-A: NAME.gui became NAME.exe
noteWindowsName :: Reporting.Style -> GuiApp.Plan -> IO ()
noteWindowsName style plan =
  if GuiApp._win plan then Reporting.note style (GuiApp.windowsNameNote plan) else return ()


-- | COMPAT-2: does this output ask for a program (not /dev/null, not a type or clone dump)?
generatesProgram :: Maybe Output -> Bool
generatesProgram maybeOutput =
  case maybeOutput of
    Just DevNull -> False
    Just (Types _) -> False
    Just (Mono _) -> False
    _ -> True


-- | R4b: the linked program of a native .gui, beside its page (elm-stuff/firmiana-gui); removed after it has packed itself
nativeApp :: FilePath -> FilePath
nativeApp html =
  FP.replaceFileName html "app"



-- | DX0: the C file of a C output, and the executable to make of it (Native.cPathFor: elm-stuff/firmiana-native/NAME.c)
cOutput :: R.Root -> Output -> Maybe (FilePath, Maybe (FilePath, Bool))
cOutput root out =
  case out of
    FmnC target -> Just (target, Nothing)
    Exe exe shown -> Just (R.toAbsolutePath root (R.Relative (Native.cPathFor exe)), Just (exe, shown))
    Page html embedded _ ->
      let mjs = WebHtml.reactorFor html embedded (R.toAbsolutePath root (R.Relative ("elm-stuff" FP.</> "firmiana-web"))) in
      Just (R.toAbsolutePath root (R.Relative (Native.cPathFor mjs)), Just (mjs, False))
    _ -> Nothing



-- Firmiana: write the overlay module (Firmiana.Mono.Overlay) into `elm-stuff/firmiana-overlay/` of the project and
-- make that directory a source directory for this build; the result is the path to add to the root files
writeOverlay :: R.Root -> IO [FilePath]
writeOverlay root =
  do  let dir = R.toAbsolutePath root (R.Relative "elm-stuff/firmiana-overlay")
      let file = dir FP.</> Overlay.overlayFileName
      Dir.createDirectoryIfMissing True dir
      old <- Dir.doesFileExist file
      same <- if old then (== Overlay.overlaySource) <$> readFileStrict file else return False
      if same then return () else writeFile file Overlay.overlaySource
      writeFile (dir FP.</> Overlay.bitwise64FileName) Overlay.bitwise64Source
      writeFile (dir FP.</> Overlay.vectorFileName) Overlay.vectorSource
      Dir.createDirectoryIfMissing True (FP.takeDirectory (dir FP.</> VecView.wordsFileName))
      writeFile (dir FP.</> VecView.wordsFileName) VecView.wordsSource     -- H22-8: Vector.Words (compiled only when imported)
      writeFile (dir FP.</> Utf8.utf8FileName) Utf8.utf8Source     -- UTF8: Utf8 (compiled only when imported)
      mapM_ (\(n, src) -> writeFile (dir FP.</> n) src) Overlay.bitsSources     -- BITOPS
      writeFile (dir FP.</> Conc.concFileName) Conc.concSource     -- T1a: the Concurrent module (Firmiana.Mono.Concurrent)
      writeFile (dir FP.</> Lazy.lazyFileName) Lazy.lazySource     -- LAZY-1a: the Lazy module (Firmiana.Mono.Lazy)
      mapM_ (\(n, src) -> writeFile (dir FP.</> n) src) Io.ioSources     -- IO-a: Cli and Console (Firmiana.Mono.Io)
      Dir.createDirectoryIfMissing True (FP.takeDirectory (dir FP.</> HostApi.hostFileName))
      writeFile (dir FP.</> HostApi.hostFileName) HostApi.hostSource     -- GUI-R3a: Firmiana.Host (Firmiana.Mono.HostApi)
      mapM_ (\(n, src) -> writeFile (dir FP.</> n) src) Overlay.sizedSources
      Flags.setExtraSrcDir (Just dir)
      -- the elm/parser overlay is a root module of the projects that depend on elm/parser
      let elmJson = R.elm_json root
      hasJson <- Dir.doesFileExist elmJson
      jsonText <- if hasJson then readFileStrict elmJson else return ""
      let usesParser = "elm/parser" `List.isInfixOf` jsonText
      let usesRandom = "elm/random" `List.isInfixOf` jsonText
      let usesTime = "\"elm/time\"" `List.isInfixOf` jsonText       -- E2 step 5
      -- the overlays of elm/json and elm/bytes import the package: whenever elm.json lists it, as a direct or as an indirect
      -- dependency (L42: an application may reach it only through another package; for a build to C Details.verifyApp counts
      -- it as direct, so that the overlay can import it)
      let usesJson = "\"elm/json\"" `List.isInfixOf` jsonText
      let usesBytes = "\"elm/bytes\"" `List.isInfixOf` jsonText
      let usesRegex = "\"elm/regex\"" `List.isInfixOf` jsonText
      writeWrapperFiles dir usesJson     -- GUI-R3b: Firmiana.Host.Dialog, Firmiana.Host.File, with elm/json only
      writeFile (dir FP.</> "FileSystem.fmn") (FsOverlay.fileSystemSource usesBytes usesTime)     -- IO-d: Bytes and Time.Posix parts as listed
      writeFile (dir FP.</> "Console.fmn") (Stdin.consoleSource usesBytes)     -- IO-c: readChunk and readAllBytes as listed
      let optional used name source =
            do  let f = dir FP.</> name
                if used
                  then writeFile f source >> return [f]
                  else do  gone <- Dir.doesFileExist f
                           if gone then Dir.removeFile f else return ()
                           return []
      parserFiles <- optional usesParser Overlay.parserFileName Overlay.parserSource
      randomFiles <- optional usesRandom Overlay.randomFileName Overlay.randomSource
      timeFiles <- optional usesTime Overlay.timeFileName Overlay.timeSource
      jsonFiles <- optional usesJson Overlay.jsonFileName Overlay.jsonSource
      bytesFiles <- optional usesBytes Overlay.bytesFileName Overlay.bytesSource
      regexFiles <- optional usesRegex Overlay.regexFileName Overlay.regexSource
      browserFiles <- optional ("\"elm/browser\"" `List.isInfixOf` jsonText) Overlay.browserFileName Overlay.browserSource     -- DOM-b
      -- H21b: the sorts of the List module are written on the Vector, unless the project has a module `Vector` of its own (which wins
      -- over the overlay's: the overlay must not import it); then the list variant is written
      own <- hasOwnVector root jsonText
      -- ITER-a: Step and Iter (Firmiana.IterOverlay); Iter's Vector conversions only with the overlay's Vector
      writeFile (dir FP.</> IterOverlay.stepFileName) IterOverlay.stepSource
      writeFile (dir FP.</> IterOverlay.iterFileName) (if own then IterOverlay.iterNoVectorSource else IterOverlay.iterSource)
      writeFile (dir FP.</> IterOverlay.iterNoVectorFileName) IterOverlay.iterNoVectorSource
      writeFile (dir FP.</> IterOverlay.llistFileName) IterOverlay.llistSource     -- ITER-f: LList, the bridge to Lazy
      let sortFile = dir FP.</> Overlay.sortFileName
      writeFile sortFile (if own then Overlay.sortListSource else Overlay.sortSource)
      writeFile (dir FP.</> "FmnOverlaySort.list.txt") Overlay.sortListSource      -- read instead by Build.sortOverlaySource when a package exposes a `Vector`
      return (file : sortFile : parserFiles ++ randomFiles ++ timeFiles ++ jsonFiles ++ bytesFiles ++ regexFiles ++ browserFiles)


-- | T1a-2, JS-a: for a build to JavaScript, the modules of Firmiana.JsOverlay (Concurrent, the sized integers up to 32 bits, Float32,
-- Float64) are written to `elm-stuff/firmiana-overlay-js/`; they are not roots, so a program that imports none of them is generated
-- exactly as before
writeJsOverlays :: R.Root -> IO [FilePath]
writeJsOverlays root =
  do  let dir = R.toAbsolutePath root (R.Relative "elm-stuff/firmiana-overlay-js")
      Dir.createDirectoryIfMissing True dir
      hasJson <- Dir.doesFileExist (R.elm_json root)
      jsonText <- if hasJson then readFileStrict (R.elm_json root) else return ""
      -- PKG-FMN: only a direct dependency can be imported in a build to JavaScript (one to C lets the overlay import indirect ones too)
      direct <- directPackages root
      let fsText = FsOverlay.fileSystemSource ("elm/bytes" `elem` direct) ("elm/time" `elem` direct)
      let conText = Stdin.consoleSource ("elm/bytes" `elem` direct)     -- IO-c
      own <- hasOwnVector root jsonText     -- ITER-a
      writeFile (dir FP.</> IterOverlay.iterNoVectorFileName) IterOverlay.iterNoVectorSource
      let srcOf o = case JsO.joModule o of
            "FileSystem" -> o { JsO.joSource = fsText }
            "Console" -> o { JsO.joSource = conText }
            "Iter" | own -> o { JsO.joSource = IterOverlay.iterNoVectorSource }
            _ -> o
      let usesJson = "\"elm/json\"" `List.isInfixOf` jsonText
      mapM_ (\o -> writeIfChanged dir (srcOf o)) [ o | o <- JsO.jsOverlays, usesJson || JsO.joModule o `notElem` HostServices.wrapperModuleNames ]     -- IO-d
      if usesJson then return () else removeWrapperFiles dir     -- GUI-R3b
      Flags.setExtraSrcDir (Just dir)
      return []
  where
    writeIfChanged dir o =
      do  let file = dir FP.</> JsO.joFile o
          old <- Dir.doesFileExist file
          same <- if old then (== JsO.joSource o) <$> readFileStrict file else return False
          Dir.createDirectoryIfMissing True (FP.takeDirectory file)     -- GUI-R3a: Firmiana/Host.fmn
          if same then return () else writeFile file (JsO.joSource o)


-- | PKG-FMN: the same before the other commands that build a package (diff, bump), when it has .fmn modules
writePackageOverlays :: R.Root -> IO ()
writePackageOverlays root =
  do  isFmn <- FmnPackage.isProject root
      if isFmn then writeJsOverlays root >> return () else return ()


-- | GUI-R3b: the wrappers of the GUI host's services (Firmiana.Mono.HostServices) use elm/json: written to the overlay directory when the
-- manifest lists it, else removed
writeWrapperFiles :: FilePath -> Bool -> IO ()
writeWrapperFiles dir usesJson =
  if usesJson
    then mapM_ (\(n, src) -> do { Dir.createDirectoryIfMissing True (FP.takeDirectory (dir FP.</> n)); writeFile (dir FP.</> n) src }) HostServices.wrapperFiles
    else removeWrapperFiles dir


removeWrapperFiles :: FilePath -> IO ()
removeWrapperFiles dir =
  mapM_ (\(n, _) -> do { there <- Dir.doesFileExist (dir FP.</> n); if there then Dir.removeFile (dir FP.</> n) else return () }) HostServices.wrapperFiles


-- | does a source directory of elm.json hold a module named `Vector` (`Vector.elm` or `Vector.fmn`)? A package has `src` alone
hasOwnVector :: R.Root -> String -> IO Bool
hasOwnVector root jsonText =
  do  let listed = quoted (takeWhile (/= ']') (drop 1 (dropWhile (/= '[') (afterKey jsonText))))
      let dirs = if key `List.isInfixOf` jsonText then listed else ["src"]
      found <- mapM (\d -> mapM (\e -> Dir.doesFileExist (R.toAbsolutePath root (R.Relative (d FP.</> "Vector" FP.<.> e)))) ["elm", "fmn"]) dirs
      return (or (concat found))
  where
    key = "\"source-directories\""
    afterKey t = case [ drop (length key) r | r <- List.tails t, key `List.isPrefixOf` r ] of { r : _ -> r; [] -> "" }
    quoted t = case dropWhile (/= '"') t of { '"' : r -> let (a, b) = break (== '"') r in a : quoted (drop 1 b); _ -> [] }


readFileStrict :: FilePath -> IO String
readFileStrict path =
  do  s <- readFile path
      length s `seq` return s



-- GET INFORMATION


getStyle :: Maybe ReportType -> IO Reporting.Style
getStyle report =
  case report of
    Nothing -> Reporting.terminal
    Just Json -> return Reporting.json


getMode :: Bool -> Bool -> Task DesiredMode
getMode debug optimize =
  case (debug, optimize) of
    (True , True ) -> Task.throw Exit.MakeCannotOptimizeAndDebug
    (True , False) -> return Debug
    (False, False) -> return Dev
    (False, True ) -> return Prod


getExposed :: Details.Details -> Task (NE.List Module.Name)
getExposed (Details.Details _ validOutline _ _ _ _) =
  case validOutline of
    Details.ValidApp _ ->
      Task.throw Exit.MakeAppNeedsFileNames

    Details.ValidPkg _ exposed _ ->
      case exposed of
        [] -> Task.throw Exit.MakePkgNeedsExposing
        m:ms -> return (NE.List m ms)



-- BUILD PROJECTS


buildExposed :: File.Writer R.PROJECT -> Reporting.Style -> R.Root -> R.Stuff -> Details.Details -> Maybe FilePath -> NE.List Module.Name -> Task ()
buildExposed writer style root stuff details maybeDocs exposed =
  let
    docsGoal = maybe Build.ignoreDocs Build.writeDocs maybeDocs
  in
  Task.eio Exit.MakeCannotBuild $
    Build.fromExposed writer style root stuff details docsGoal exposed


buildPaths :: File.Writer R.PROJECT -> Reporting.Style -> R.Root -> R.Stuff -> Details.Details -> NE.List FilePath -> Task Build.Artifacts
buildPaths writer style root stuff details paths =
  Task.eio Exit.MakeCannotBuild $
    Build.fromPaths writer style root stuff details paths



-- GET MAINS


getMains :: Build.Artifacts -> [Module.Name]
getMains (Build.Artifacts _ _ roots modules) =
  Maybe.mapMaybe (getMain modules) (NE.toList roots)


getMain :: [Build.Module] -> Build.Root -> Maybe Module.Name
getMain modules root =
  case root of
    Build.Inside name ->
      if any (isMain name) modules
      then Just name
      else Nothing

    Build.Outside name _ (Opt.LocalGraph maybeMain _ _) ->
      case maybeMain of
        Just _  -> Just name
        Nothing -> Nothing


isMain :: Module.Name -> Build.Module -> Bool
isMain targetName modul =
  case modul of
    Build.Fresh name _ (Opt.LocalGraph maybeMain _ _) ->
      Maybe.isJust maybeMain && name == targetName

    Build.Cached name mainIsDefined _ ->
      mainIsDefined && name == targetName



-- HAS ONE MAIN


hasOneMain :: Build.Artifacts -> Task Module.Name
hasOneMain (Build.Artifacts _ _ roots modules) =
  case roots of
    NE.List root [] -> Task.mio Exit.MakeNoMain (return $ getMain modules root)
    NE.List _ (_:_) -> Task.throw Exit.MakeMultipleFilesIntoHtml



-- GET MAINLESS


getNoMains :: Build.Artifacts -> [Module.Name]
getNoMains (Build.Artifacts _ _ roots modules) =
  Maybe.mapMaybe (getNoMain modules) (NE.toList roots)


getNoMain :: [Build.Module] -> Build.Root -> Maybe Module.Name
getNoMain modules root =
  case root of
    Build.Inside name ->
      if any (isMain name) modules
      then Nothing
      else Just name

    Build.Outside name _ (Opt.LocalGraph maybeMain _ _) ->
      case maybeMain of
        Just _  -> Nothing
        Nothing -> Just name



-- GENERATE


generate :: File.Writer R.PROJECT -> Reporting.Style -> FilePath -> B.Builder -> NE.List Module.Name -> Task ()
generate writer style target builder names =
  Task.io $
    do  Dir.createDirectoryIfMissing True (FP.takeDirectory target)
        File.writeBuilder writer target builder
        Reporting.reportGenerate style names target



-- TO BUILDER


data DesiredMode = Debug | Dev | Prod


toBuilder :: Maybe Bool -> R.Stuff -> Details.Details -> DesiredMode -> Build.Artifacts -> Task B.Builder
toBuilder domRecover stuff details desiredMode artifacts =      -- COMPAT-3: --dom-recover (Firmiana.JsDomPatch)
  Task.mapError Exit.MakeBadGenerate $
    case desiredMode of
      Debug -> Generate.debug domRecover stuff details artifacts
      Dev   -> Generate.dev   domRecover stuff details artifacts
      Prod  -> Generate.prod  domRecover stuff details artifacts



-- PARSERS


reportType :: Parser ReportType
reportType =
  Parser
    { _singular = "report type"
    , _plural = "report types"
    , _parser = \string -> if string == "json" then Just Json else Nothing
    , _suggest = \_ -> return ["json"]
    , _examples = \_ -> return ["json"]
    }


output :: Parser Output
output =
  Parser
    { _singular = "output file"
    , _plural = "output files"
    , _parser = parseOutput
    , _suggest = \_ -> return []
    , _examples = \_ -> return [ "elm.js", "index.html", "x.c", "hello", "/dev/null" ]
    }


parseOutput :: String -> Maybe Output
parseOutput name
  | isDevNull name      = Just DevNull
  | hasExt ".html" name = Just (Html name)
  | hasExt ".gui"  name = Just (Gui name)     -- GUI-R1: a packed desktop app (GuiApp)
  | hasExt ".js"   name = Just (JS name)
  | hasExt ".optc" name = Just (C name)
  | hasExt ".c"    name = Just (FmnC name)
  | hasExt ".types" name = Just (Types name)
  | hasExt ".mono" name = Just (Mono name)
  | hasExt ".wasm" name = Just (Exe name True)     -- W0: a WASI command (implies --target=wasm: Wasm.impliedTarget)
  | hasExt ".mjs" name  = Just (Exe name True)     -- W2: a WASM reactor and its JavaScript module (WasmReactor)
  | hasExt ".exe" name  = Just (Exe name True)     -- WIN-A: --target=win64 (Win64.outputProblem)
  | null (FP.takeExtension name) && not (null (FP.takeFileName name)) = Just (Exe name True)     -- DX0: no extension
  | otherwise           = Nothing


-- COMPAT-3: --dom-recover=on|off
domRecoverParser :: Parser Bool
domRecoverParser =
  Parser
    { _singular = "on or off"
    , _plural = "on or off"
    , _parser = \s -> case s of { "on" -> Just True; "off" -> Just False; _ -> Nothing }
    , _suggest = \_ -> return ["on", "off"]
    , _examples = \_ -> return ["on", "off"]
    }


docsFile :: Parser FilePath
docsFile =
  Parser
    { _singular = "json file"
    , _plural = "json files"
    , _parser = \name -> if hasExt ".json" name then Just name else Nothing
    , _suggest = \_ -> return []
    , _examples = \_ -> return ["docs.json","documentation.json"]
    }


hasExt :: String -> String -> Bool
hasExt ext path =
  FP.takeExtension path == ext && length path > length ext


isDevNull :: String -> Bool
isDevNull name =
  name == "/dev/null" || name == "NUL" || name == "$null"
