{-# OPTIONS_GHC -Wall -Werror=missing-fields #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Program
  ( generate
  , generateWith
  , generateFor
  )
  where


-- Firmiana.Mono.CGen: program assembly: the C file of a Mono program.


import Control.Exception (evaluate)
import Control.Monad (forM_, unless, when)
import Control.Monad.State.Strict (execState, gets, modify', runState)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import qualified Firmiana.DevBuild as DevBuild
import qualified Firmiana.Mono.CGen.MapInline as MapInline
import qualified Firmiana.Mono.LeafInline as LeafInline
import qualified Firmiana.Mono.Erase as Erase
import qualified Firmiana.Mono.Extern as MonoExtern
import qualified Firmiana.Mono.ExternAsync as ExternAsync
import qualified Firmiana.Mono.FfiBuilderCheck as FfiBuilderCheck
import qualified Firmiana.Mono.Loop as Loop
import qualified Firmiana.Mono.FfiLoop as FfiLoop
import qualified Firmiana.Mono.Stdin as Stdin
import qualified Firmiana.Mono.ExternTask as ExternTask
import qualified Firmiana.Mono.FileSystem as FileSystem
import qualified Firmiana.Mono.Io as Io
import qualified Firmiana.Mono.WebMisc as WebMisc
import qualified Firmiana.Mono.MtExit as MtExit
import qualified Firmiana.Mono.MtMode as MtMode
import qualified Firmiana.Mono.VecView as VecView
import qualified Firmiana.Mono.Utf8 as Utf8
import qualified Firmiana.Mono.MtSelect as MtSelect
import qualified Firmiana.Mono.MtSched as MtSched
import qualified Firmiana.Mono.MtSites as MtSites
import Firmiana.Mono.CRuntime (bytesRuntime, closureRuntime, closureRuntimeMt, fdlibmRuntime, ffiRuntime, ffiRuntimeMt, ffiVecRuntime, ffiVecRuntimeMt, jsArrayRuntime, jsArrayRuntimeMt, jsonRuntime, listRuntime, platformRuntime, portsRuntime, prelude, preludeMt, schedRuntime, regexRuntime, vdomRuntime, vdomDiffRuntime, vdomDiffRuntimeMt, sizedRuntime, sortRuntime, sortRuntimeMt, stringRuntime, stringRuntimeMt, strGrowRuntime, strGrowRuntimeMt, strGrowJoinRuntime, vectorRuntime, vectorRuntimeMt, vectorViewRuntime)
import Firmiana.Mono.Program (Shape(..), programShape)
import Firmiana.Mono.ManagerOrder (Entry)
import Firmiana.Mono.ManagerTable (Slot(..), managerSlots, mapPairs)
import Firmiana.Mono.Concurrent (concRuntime, concRuntimeMt, concUsed, patchSched)
import Firmiana.Mono.Lazy (lazyRuntime, lazyRuntimeMt, lazyUsed)
import Firmiana.Mono.Cell (cellRuntime, cellUsed)
import Firmiana.Mono.WasmHost (hostRuntime, hostUsed)
import qualified Firmiana.Mono.HostApi as HostApi
import Firmiana.Mono.WebHttp (httpRuntime, httpUsed)
import Firmiana.Mono.WebFile (fileRuntimeFor)
import qualified Firmiana.Mono.VDom as VDom
import qualified Firmiana.Mono.BrowserProgram as BrowserProgram
import qualified Firmiana.Mono.StaticPage as StaticPage
import qualified Firmiana.Mono.BrowserFx as BrowserFx
import Firmiana.Mono.Free (captures, refClass)
import Firmiana.Mono.Class (Class)
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout
import Firmiana.Mono.Unbox (workerSuffix)
import qualified Firmiana.Mono.Derived as Derived
import qualified Firmiana.Mono.InitSplit as InitSplit
import qualified Firmiana.Mono.StrideGuardCheck as StrideGuardCheck
import qualified Firmiana.Mono.Sized as Sized
import qualified Firmiana.Mono.CaseSwitch as CaseSwitch

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, settle, loosely, indented, failWith, restart, isFunction, siteMark, HKey(..), helperMark, helper, isJustV)
import Firmiana.Mono.CGen.CText (constText, functionName, globalName, valueName, signature, staticString)
import Firmiana.Mono.CGen.Structs (structsOf, allObjects, structDef)
import Firmiana.Mono.CGen.Values (allocSitesOn, siteBlock)
import Firmiana.Mono.CGen.VectorHelpers (vecDescDef)
import Firmiana.Mono.CGen.Closures (closureTypes, genClosure)
import Firmiana.Mono.CGen.Helpers (genHelpers)
import Firmiana.Mono.CGen.Functions (genFunction, genValue)
import qualified Firmiana.Mono.CGen.StaticData as StaticData
import qualified Firmiana.Mono.CGen.Pieces as Pieces
import qualified Firmiana.Timings as Timings
import qualified ThreadSafe.Workers as Workers
import Firmiana.Mono.CGen.Pieces (CText(..), Piece(..))
import qualified Firmiana.Mono.CGen.ReplayStub as ReplayStub
import qualified Firmiana.Mono.CGen.StableName as StableName
import qualified Firmiana.Mono.CGen.ClosureRet as ClosureRet
import qualified Firmiana.Mono.CGen.ClosureSlots as ClosureSlots
import qualified Firmiana.Mono.CGen.ClosureTail as ClosureTail
import qualified Firmiana.Mono.CGen.TwinCaptures as TwinCaptures
import Firmiana.Mono.CGen.Entry (workerInit, stepperSection, stepperMain, appStart, hostMain, outPorts, inPorts, hasPorts, workerFlags)



-- ENTRY


-- | the C text of a program, or the messages
generate :: Bool -> MProgram -> IO (Either [String] CText)
generate = generateWith []


-- | E2: with the order of the effect managers of Elm's JS output (Firmiana.Mono.ManagerOrder; Make computes it when the program has managers)
generateWith :: [Entry] -> Bool -> MProgram -> IO (Either [String] CText)
generateWith = generateFor True


-- | T1c-2: `native` says the build may run threads (a native executable, C file or .gui; not WASM): such a program is an MT
-- program when it reaches Concurrent.spawn (Firmiana.Mono.MtSelect)
generateFor :: Bool -> [Entry] -> Bool -> MProgram -> IO (Either [String] CText)
generateFor native order rcMode program =
  let mt = MtSelect.select native program in
  case mpMain program of
    Nothing -> return (Left [ "internal: no main" ])
    Just root ->
      -- CS-9: one after another, each in its row of FIRMIANA_TIMINGS (the self-hosted compiler evaluates a `let` where it stands)
      do
        let clones = mpClones program
        caps <- made "gen: captures" Map.size (\_ -> TwinCaptures.planted clones (captures clones))
        structs <- made "gen: layouts" length (\_ -> structsOf clones)
        objects <- made "gen: layouts" length (\_ -> allObjects structs clones)
        byId0 <- made "gen: managers" Map.size (\_ -> Map.fromList [ (mdClone d, d) | d <- clones ])
        mgrs <- made "gen: managers" length (\_ -> managerSlots order byId0 root)
        pairs <- made "gen: managers" (\p -> p `seq` 0) (\_ -> mapPairs clones)
        strided <- made "gen: fast loops" Map.size (\_ -> if rcMode then Map.intersectionWith (,) (mpStrides program) (StrideGuardCheck.strideFastDefs program caps) else Map.empty)
        -- GG-1 rule 1: the fast loops F of the stride guards (the loop as it is runs when F does not)
        hot <- made "gen: fast loops" length (\_ -> LeafInline.hotLeaves clones (mpMain program) [ Maybe.maybeToList (mdBody f) | (_, f) <- Map.elems strided ])
        let
          info = info0 { iMapped = MapInline.mapped info0 clones }
          info0 = Info byId0 caps (mpUnions program)
                    (Set.fromList objects) (Set.fromList structs) mgrs pairs (mpMembers program)
                    (mpDerived program) (mpOwnMembers program) (BrowserProgram.viewOf byId0 root)
                    (BrowserProgram.extraOf BrowserProgram.urlChangeId byId0 root, BrowserProgram.extraOf BrowserProgram.urlRequestId byId0 root) (mpUnique program) (Erase.repsOf (Map.union (Sized.sizedEnums (mpUnions program)) (Map.map usEnum (mpUnions program))) (mpUnions program)) (if rcMode then mpGuards program else Map.empty)
                    strided (StrideGuardCheck.strideCopies program)
                    (mpSlots program)
                    hot Set.empty
          -- by name: gFast and gMt are both Bool (RANGE-3 review, N1), and a field left out is an error (see the top)
          g0 = G { gOut = [], gDone = [], gWords = Pieces.noWords, gIndent = 0, gTmp = 0, gErrors = [], gSelf = Nothing, gSelfParams = [], gLooped = False, gWhere = ""
               , gHelpers = Map.empty, gPending = [], gProtos = [], gExtraObjs = Set.empty, gExtraStructs = Set.empty, gNullary = Set.empty
               , gRc = rcMode, gStrings = Map.empty, gVecDescs = Set.empty, gSite = "", gSiteTab = [], gSiteN = 0, gWhat = ""
               , gSwitch = False, gUniq = Set.empty, gDispatch = Nothing, gFast = False, gJumps = Map.empty, gMt = mt
               , gNames = Map.empty, gLive = Set.empty, gBlock = Set.empty, gRets = Map.empty, gSlots = Map.empty, gOuts = Set.empty, gRetOut = False, gColdAlloc = False }
        final <- program' info root clones structs objects g0
        extras <- Timings.timedIO "gen: literals" (\_ -> Workers.mapParts packedWhole (Pieces.pack Pieces.noWords) (if null (gErrors final) then sharedLines final else []))
        Timings.timedIO "gen: runtime files" (\_ -> let whole = assemble mt rcMode info root byId0 final extras in evaluate (either (const ()) (Timings.text . ctDigest) whole) >> return whole)


-- | a value made and measured in a row of FIRMIANA_TIMINGS; `size` evaluates it
made :: String -> (a -> Int) -> (() -> a) -> IO a
made name size make =
  Timings.timedIO name (\_ -> let x = make () in evaluate (size x) >> return x)


-- | what the functions of a program share and asked for: types, tables, prototypes of the helpers, literals (their lines go to `helperMark`)
sharedLines :: G -> [String]
sharedLines final =
  concatMap structDef (Set.toList (gExtraStructs final))
  ++ map objectDef (Set.toList (gExtraObjs final)) ++ concatMap vecDescDef (Set.toList (gVecDescs final)) ++ reverse (gProtos final)
  ++ [ "static fmn_hdr fmn_nul" ++ show t ++ " = { FMN_IMMORTAL, " ++ show t ++ "u, 0, 0 };" | t <- Set.toList (gNullary final), t > 1 ]
  ++ [ staticString str name | (str, name) <- Map.toList (gStrings final) ]


packedWhole :: (Piece, Pieces.Words) -> ()
packedWhole (piece, ws) =
  Timings.texts (Set.toList ws ++ (case piece of { Packed _ ls -> ls; Loose l -> [l] }))


-- | the C text around what the generator wrote, or the messages; `extras`: `sharedLines`, packed
assemble :: Bool -> Bool -> Info -> CloneId -> Map.Map CloneId MDef -> G -> [(Piece, Pieces.Words)] -> Either [String] CText
assemble mt rcMode info root byId0 final extras =
      let
        -- CS-3: the searches below read digests of the C (Firmiana.Mono.CGen.Pieces): `written`, of what the generator wrote, and `body`,
        -- of what is left of it with the lines that are put in here
        done = reverse (gDone final)
        digestOf known ps = Pieces.digest (List.foldl' Pieces.wordsOf known [ l | Loose l <- ps ]) (concatMap wholeOf ps)
        wholeOf p = case p of { Packed _ ls -> ls; Loose l -> Pieces.kept l }
        written = digestOf (gWords final) done
      in
      case reverse (gErrors final) of
        -- DOM-d: Browser.Events and Browser.Navigation need a page (their kernels use the browser program's runtime)
        [] | null (BrowserProgram.viewOf byId0 root), "fmn_bx_" `List.isInfixOf` written ->
          Left [ "This program uses Browser.Events or Browser.Navigation, which need a page: main must be Browser.element, "
                 ++ "Browser.document or Browser.application (Browser.sandbox has no subscriptions or commands)." ]
        [] | names@(_ : _) <- StableName.clashes (Map.elems (gStrings final) ++ Map.elems (gHelpers final)) ->
          Left [ "internal: two strings or two helper functions of the program have the same C name: " ++ List.intercalate ", " names ]
        [] ->
          let lazyOut = lazyUsed (digestOf (gWords final) [ p | p <- done, not (isLazyPiece p) ])
              -- COMPAT-FIX1 (1): a browser program without managers that still gets the scheduler (elm/file) keeps fmn_sched.h's loop only
              pieces = if isJustV (iView info) && null (iMgrs info) then ReplayStub.dropStub usesSched pieces0 else pieces0
              body = if isJustV (iView info) && null (iMgrs info) then digestOf bodyWords pieces else body0
              bodyWords = Set.unions (gWords final : map snd extras)
              pieces0 = concatMap finished done
              finished p =
                case p of
                  Packed _ _ -> [p]
                  Loose l
                    | isLazyLine l -> [ Loose (unLazy l) | lazyOut ]
                    | l == helperMark -> map fst extras
                    | l == siteMark -> map Loose ((if mt then MtSites.siteBlockMt else siteBlock) (reverse (gSiteTab final)))
                    | l == CaseSwitch.pragmaMark -> map Loose (if gSwitch final then CaseSwitch.gccPragma else [])
                    | l == "  /* PK_RELEASE */" -> [ Loose "  fmn_us_release();" | pkUsed ]
                    | otherwise -> [p]
              body0 = digestOf bodyWords pieces0
              isLazyPiece p = case p of { Loose l -> isLazyLine l; Packed _ _ -> False }
              isLazyLine l = lazyMark `List.isPrefixOf` dropWhile (== ' ') l
              unLazy l = let (ind, rest) = span (== ' ') l in ind ++ drop (length lazyMark) rest
              pkUsed = any (`List.isInfixOf` written) ["fmn_pk_", "fmn_us_slice("]     -- the position cache of the string kernels (fmn_us_at)
              -- the closure runtime (words, apply functions) only for programs that use closures, the sort runtime for sorts
              usesSched = any (`List.isInfixOf` body0) ["fmn_task_", "fmn_bag_leaf", "fmn_bag_batch", "fmn_bag_map", "fmn_mgr_def", "fmn_file_"]     -- WEB-file: its tasks
              -- T1a: a program that calls a kernel of Concurrent gets the patched scheduler and runtime/fmn_conc.h after it
              usesConc = usesSched && concUsed body
              -- T1c-3 review: an MT program with workers (runtime/fmn_mt_work.h)
              mtConc = mt && usesConc
              schedText0 = if usesConc then either (\e -> "#error \"" ++ e ++ "\"\n") id (patchSched schedRuntime) ++ "\n" ++ MtMode.pick mt concRuntime concRuntimeMt else schedRuntime
              -- IO-a: a program that reaches a shim of runtime/fmn_io.h gets it before the scheduler, whose loops stop at Cli.exit
              usesIoRt = Io.bodyUsesIo body
              schedText1 = if usesIoRt then either (\e -> "#error \"" ++ e ++ "\"\n") id (Io.patchSched schedText0) else schedText0
              -- WEB-misc: the binding of Bytes.getHostEndianness, only in programs that call it
              schedText2 = if WebMisc.bodyUsesEndian body then either (\e -> "#error \"" ++ e ++ "\"\n") id (WebMisc.patchSched schedText1) else schedText1
              schedText3 = if WebMisc.bodyUsesZone body then either (\e -> "#error \"" ++ e ++ "\"\n") id (WebMisc.patchZone schedText2) else schedText2
              -- FFI-e2: the hooks of an asynchronous extern task, last (the loop text of IO's patch is kept)
              -- IO-c: the poll wait of runtime/fmn_loop.h (asynchronous extern tasks, the runner's stdin lines)
              usesLoopRt = FfiLoop.usesLoop body || mtConc     -- GUI-R4e: also every program with C FFI sources (fmn_post, fmn_ffi_watch); T1c-3: every MT program (the workers post to the loop thread)
              schedText4 = if usesLoopRt then either (\e -> "#error \"" ++ e ++ "\"\n") id (Loop.patchSched schedText3) else schedText3
              schedText5 = if ExternAsync.usesAsync body then either (\e -> "#error \"" ++ e ++ "\"\n") id (ExternAsync.patchSched schedText4) else schedText4
              -- DOM-d: the bindings of elm/browser's effect modules and navigation (Firmiana.Mono.BrowserFx), only in programs that use them
              schedText6 = if BrowserFx.bodyUsesBrowserFx body then either (\e -> "#error \"" ++ e ++ "\"\n") id (BrowserFx.patchSched schedText5) else schedText5
              -- DOM-d: a browser program's event loop runs a replayed trace natively (FMN_DOM_EVENTS)
              schedText7 = if "fmn_browser_" `List.isInfixOf` body then either (\e -> "#error \"" ++ e ++ "\"\n") id (BrowserFx.patchReplay schedText6) else schedText6
              -- GUI-R3a: a host binding that no host takes fails, only in programs that make one (Firmiana.Mono.HostApi)
              schedText8 = if hostUsed body then either (\e -> "#error \"" ++ e ++ "\"\n") id (HostApi.patchSched schedText7) else schedText7
              -- T1c-2: an MT program with Concurrent's scheduler: the domain hooks of the owner check (Firmiana.Mono.MtSched), last
              schedText = if mtConc then either (\e -> "#error \"" ++ e ++ "\"\n") id (MtSched.patchSched schedText8) else schedText8
              usesPorts = any (`List.isInfixOf` body) ["fmn_app_start", "fmn_port_in_def", "fmn_port_out_def"]
              builderCheck = FfiBuilderCheck.patchBuilders (ExternAsync.usesAsync body)     -- R2 #4: the builders' thread check
              top =
                   ((if usesSched then "#define _POSIX_C_SOURCE 200809L      /* E2: the clock and the timers of runtime/fmn_sched.h */\n" else "")
                    ++ (if rcMode then "#define FMN_RC 1\n" else "") ++ (if DevBuild.production () then "" else "#define FMN_DEV 1\n") ++ MtMode.mtDefine mt ++ MtExit.exitRuntime mtConc ++ MtMode.pick mt prelude preludeMt ++ "\n"     -- T1c-1, T1c-2: MT by the reachability of spawn
                    ++ (if MonoExtern.protoMarker `List.isInfixOf` body || usesIoRt then builderCheck (MtMode.pick mtConc ffiRuntime ffiRuntimeMt) ++ "\n" else "")     -- FFI-a1; IO-b: fmn_io.h's strings
                    ++ (if MonoExtern.userExterns body then builderCheck (MtMode.pick mtConc ffiVecRuntime ffiVecRuntimeMt) ++ "\n" else "")     -- FFI-b
                    ++ (if MonoExtern.userExterns body || FileSystem.bodyUsesFs body || Stdin.bodyUsesStdin body then builderCheck FileSystem.ffiBytesRuntime ++ "\n" else "")     -- IO-d: FFI-D2's Bytes row
                    ++ (if FileSystem.bodyUsesFs body then MtMode.pick mtConc FileSystem.fsRuntime FileSystem.fsRuntimeMt ++ "\n" else "")     -- IO-d: FileSystem's shims
                    ++ (if "fmn_hash_" `List.isInfixOf` body then Derived.hashRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fmn_vector_", "FMN_VECTOR_", "fmn_utf_"] then MtMode.pick mt vectorRuntime vectorRuntimeMt ++ "\n" else "")
                    ++ (if "fmn_list_reverse" `List.isInfixOf` body then listRuntime ++ "\n" else "")     -- RT-PERF2 4
                    ++ (if VecView.viewRuntimeUsed body then vectorViewRuntime ++ "\n" else "")     -- H22-8, after the Vector runtime
                    ++ (if Utf8.utf8RuntimeUsed body then Utf8.utf8Runtime ++ "\n" else "")     -- UTF8, after the Vector runtime
                    ++ (if any (`List.isInfixOf` body) ["fmn_word", "fmn_ap0", "fmn_apN", "fmn_task_", "fmn_bag_leaf", "fmn_bag_batch", "fmn_bag_map", "fmn_mgr_def", "fmn_port_", "fmn_ja_", "fmn_us_", "fmn_pk_", "fmn_json_", "fmn_jd_", "fmn_bytes_", "fmn_re_", "fmn_vsort", "fmn_vdom_", "fmn_file_", "fmn_lazy_"] then MtMode.pick mt closureRuntime closureRuntimeMt ++ "\n" else "")
                    ++ (if lazyUsed body then MtMode.pick mt lazyRuntime lazyRuntimeMt ++ "\n" else "")     -- LAZY-1a: the cells of Lazy, after the closure runtime
                    ++ (if cellUsed body then cellRuntime ++ "\n" else "")     -- T5-rules4: the write of Kernel.IORef
                    ++ (if "fmn_vsort" `List.isInfixOf` body then MtMode.pick mt sortRuntime sortRuntimeMt ++ "\n" else "")
                    ++ (if "fmn_fd_" `List.isInfixOf` body then fdlibmRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fmn_sz_", "FMN_SZ_"] then sizedRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fmn_ja_", "fmn_json_", "fmn_jd_", "fmn_port_", "fmn_vdom_", "fmn_file_"] then MtMode.pick mt jsArrayRuntime jsArrayRuntimeMt ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fmn_us_", "fmn_pk_", "fmn_json_", "fmn_jd_", "fmn_port_", "fmn_bytes_", "fmn_re_", "fmn_vdom_", "fmn_file_"] then MtMode.pick mt stringRuntime stringRuntimeMt ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fmn_str_append_", "fmn_us_join_r("] then MtMode.pick mt strGrowRuntime strGrowRuntimeMt ++ "\n" else "")     -- STR-4
                    ++ (if "fmn_us_join_r(" `List.isInfixOf` body then strGrowJoinRuntime ++ "\n" else "")
                    -- the kernels of elm/json and elm/bytes, after the runtimes they are written with
                    ++ (if any (`List.isInfixOf` body) ["fmn_json_", "fmn_jd_", "fmn_port_", "fmn_vdom_", "fmn_file_"] then jsonRuntime ++ "\n" else "")     -- WEB-file: descriptions are JSON
                    ++ (if "fmn_bytes_" `List.isInfixOf` body then bytesRuntime ++ "\n" else "")
                    ++ (if "fmn_re_" `List.isInfixOf` body then regexRuntime ++ "\n" else "")
                    ++ (if "fmn_vdom_" `List.isInfixOf` body then vdomRuntime ++ "\n" else "")     -- DOM-a
                    ++ (if "fmn_browser_" `List.isInfixOf` body then MtMode.pick mt vdomDiffRuntime vdomDiffRuntimeMt ++ "\n" else "")     -- DOM-b
                    ++ (if WebMisc.bodyUsesUrl body then WebMisc.urlRuntime ++ "\n" else "")     -- WEB-misc
                    ++ (if any (`List.isInfixOf` body) ["fmn_bag_", "fmn_app_model"] then platformRuntime ++ "\n" else "")
                    -- E2: the scheduler and the dispatch, only for programs that use a task, a bag or a manager
                    -- E3a: in a program with ports or flags, fmn_sched.h's E2 section of the ports (under FMN_TAG_JNULL) is replaced by
                    -- runtime/fmn_ports.h, so it is skipped; fmn_sched.h itself is unchanged, and so is the C of every other program
                    ++ ExternTask.runtimeBefore body usesPorts     -- FFI-e1
                    ++ (if usesIoRt then MtMode.pick mtConc Io.ioRuntime Io.ioRuntimeMt ++ "\n" else "")     -- IO-a
                    ++ (if usesSched && usesLoopRt then Loop.loopRuntime ++ "\n" ++ FfiLoop.ffiLoopRuntime body else "")     -- IO-c; GUI-R4e
                    ++ (if usesSched then (if usesPorts then "#undef FMN_TAG_JNULL          /* E3a: the ports are in fmn_ports.h */\n" else "")
                                          ++ schedText ++ "\n"
                                          ++ (if hostUsed body then hostRuntime ++ "\n" else "")     -- W2b: the host binding
                                          ++ (if httpUsed body then httpRuntime ++ "\n" else "")     -- WEB-http: elm/http's binding
                                          ++ fileRuntimeFor body     -- WEB-file: elm/file's values and bindings (Http alone: a stub)
                                          ++ (if BrowserFx.bodyUsesBrowserFx body then BrowserFx.browserFxRuntime ++ "\n" else "")     -- DOM-d
                                          ++ (if usesPorts then "#define FMN_TAG_JNULL  0xFFE0u\n" else "") else "")
                    -- E3a, E3b: the host interface of ports and flags (its port part needs the scheduler, above)
                    ++ (if usesPorts then portsRuntime ++ "\n" else "")
                    ++ (if usesPorts && any (`List.isInfixOf` body) ["fmn_runner_flags()", "fmn_runner_exit_port()", "fmn_runner_input()"] then Io.runnerRuntime ++ "\n" else "")     -- IO-b
                    ++ Stdin.runnerInputRuntime body     -- IO-c: `port input`
                    ++ ExternAsync.runtimePre body                 -- FFI-e2
                    ++ ExternTask.runtimeAfterWith mtConc (ExternAsync.runtimeMid body) body usesPorts      -- FFI-e1 (FFI-e2: the thread check)
                    ++ ExternAsync.runtimeAfter mtConc body               -- FFI-e2
                    ++ (if Stdin.bodyUsesStdin body then Stdin.stdinRuntime ++ "\n" else "")     -- IO-c: Console's reads
                    ++ "\n")
          in Right (CText top pieces (top ++ body))
        errs -> Left errs


-- | CS-7: the types, then the prototypes, closures, functions and values, each by itself (`part`; the workers of ThreadSafe.Workers
-- share them), then the rest, which needs what they asked for: the helpers and, in `generateFor`, the literals
program' :: Info -> CloneId -> [MDef] -> [[Class]] -> [[Class]] -> G -> IO G
program' info root clones structs objects g0 =
  do  statics <- made "gen: static data" Map.size (\_ -> StaticData.staticIds info root clones)
      closures <- made "gen: static data" length (\_ -> StaticData.staticClosureClones info statics clones)
      let values = [ d | d <- allValues, not (Map.member (mdClone d) statics) ]
      types <- step "gen: declarations" g0 opening
      tabled <- step "gen: tables" types (typing closures)
      signs <- apart tabled "gen: prototypes" (map Sign funs)
      before <- step "gen: declarations" tabled (joined signs (map Sign funs) >> declaring values)
      parts <- apart before "gen: closures" (map Closure closures)
      bodies <- apart before "gen: functions" (map Fun funs ++ map (Val (InitSplit.apart values)) values)
      (staticChecks, done) <- Timings.timedIO "gen: static data" (\_ ->
        let (checks, after) = runState (closing statics closures (joined parts (map Closure closures))) before
        in evaluate (ready after) >> return (checks, after))
      written <- step "gen: helpers" done (joined bodies (map Fun funs ++ map (Val (InitSplit.apart values)) values) >> asking info root >> genHelpers info)
      step "gen: entry" written (ending info root clones values staticChecks)
  where
    -- each step is evaluated when it ends (the rows of FIRMIANA_TIMINGS are inside that of the C generation)
    step name g act = Timings.timedIO name (\_ -> let after = execState act g in evaluate (ready after) >> return after)
    apart g name us = Timings.timedIO name (\_ -> if allocSitesOn then return [] else Workers.mapParts ready (\part' -> execState (mapM_ (part info) part' >> settle) (empty g)) us)
    joined outs us = if allocSitesOn then mapM_ (part info) us >> settle else mapM_ absorb outs     -- the allocation sites count through the program
    funs = [ d | d <- clones, mdClone d /= root, isFunction d ]
    allValues = [ d | d <- clones, mdClone d /= root, not (isFunction d), Nothing <- [constText info d] ]     -- FIX3: a constant has no global
    -- H22-2: values whose body is a closed residual are static C data (Firmiana.Mono.CGen.StaticData): a global initialised in C, no
    -- initialiser, no count to drop at the end: `statics`; `values` are the others

    opening =
      do  emit "/* generated by the Firmiana compiler (stage iii, slice 3b): do not edit */"
          when allocSitesOn (emit siteMark)
          loosely
          emit ""
          mapM_ emit (concatMap structDef structs)
          mapM_ emit (map objectDef objects)
          emit ""
          settle

    -- CLO-RET: the typed entries, decided before any closure or call is written; CLO-FIX1: and before the prototypes, for they depend on
    -- which functions write their result to a place of the caller (gOuts), and that on the typed entries. The parts only read these tables
    typing closures =
      do  let rets = ClosureRet.signatures (iClones info) closures clones
              slots = ClosureSlots.signatures info (Map.size rets) closures
          modify' (\g -> g { gRets = rets, gSlots = slots })
          entered <- ClosureSlots.enteredClones info closures
          let outs = ClosureTail.outClones info entered rets slots
          Set.size outs `seq` modify' (\g -> g { gOuts = outs })

    declaring values =
      do  forM_ allValues (\d -> emit ("static FMN_UNUSED " ++ classType (mdResult d) ++ " " ++ globalName d ++ ";"))
          forM_ values (\d -> emit ("static " ++ classType (mdResult d) ++ " " ++ valueName d ++ "(void);"))
          emit ""
          settle
          emit helperMark
          emit CaseSwitch.pragmaMark
          loosely

    closing :: Map.Map CloneId StaticData.SV -> [MDef] -> CG () -> CG (Map.Map CloneId StaticData.Check)
    closing statics closures theClosures =
      do  closureTypes info closures
          settle
          theClosures
          checks <- StaticData.staticSection info clones statics
          settle
          return checks


data Unit
  = Sign MDef
  | Closure MDef
  | Fun MDef
  | Val Bool MDef


part :: Info -> Unit -> CG ()
part info unit =
  case unit of
    Sign d ->
      do  toOut <- gets (Set.member (mdClone d) . gOuts)
          if toOut
            then mapM_ emit ((ClosureTail.outSignature info d ++ ";") : ClosureTail.outWrapper info d)
            else emit (signature info d ++ ";")
    Closure d -> genClosure info d >> settle
    Fun d -> genFunction info d >> settle
    Val alone d -> genValue info alone d >> settle


-- | the generator with the tables of the program and nothing written or asked for
empty :: G -> G
empty g =
  g { gOut = [], gDone = [], gWords = Pieces.noWords, gErrors = [], gHelpers = Map.empty, gPending = [], gProtos = [], gExtraObjs = Set.empty
    , gExtraStructs = Set.empty, gNullary = Set.empty, gStrings = Map.empty, gVecDescs = Set.empty, gSiteTab = [], gSiteN = 0, gSwitch = False }


-- | what a part wrote and asked for, after what is there: the result is that of one generator for both, so it does not matter where the
-- parts were cut. A new field of G that a function fills has to be in `empty` and here
absorb :: G -> CG ()
absorb p =
  modify' $ \g ->
    g { gDone = gDone p ++ gDone g
      , gWords = Set.union (gWords g) (gWords p)
      , gErrors = gErrors p ++ gErrors g
      , gHelpers = Map.union (gHelpers g) (gHelpers p)
      , gPending = gPending g ++ [ h | h@(k, _) <- gPending p, not (Map.member k (gHelpers g)) ]
      , gProtos = [ l | l <- gProtos p, l `notElem` gProtos g ] ++ gProtos g
      , gExtraObjs = Set.union (gExtraObjs g) (gExtraObjs p)
      , gExtraStructs = Set.union (gExtraStructs g) (gExtraStructs p)
      , gNullary = Set.union (gNullary g) (gNullary p)
      , gStrings = Map.union (gStrings g) (gStrings p)
      , gVecDescs = Set.union (gVecDescs g) (gVecDescs p)
      , gSwitch = gSwitch g || gSwitch p
      }


-- | a part evaluated by its worker: the text is, when it is packed
ready :: G -> ()
ready p =
  Timings.texts (gErrors p ++ Set.toList (gWords p) ++ Map.elems (gHelpers p) ++ gProtos p ++ Map.elems (gStrings p) ++ concat [ ls | Packed _ ls <- gDone p ])
    `seq` Set.size (gExtraObjs p) `seq` Set.size (gExtraStructs p) `seq` Set.size (gNullary p) `seq` Set.size (gVecDescs p) `seq` gSwitch p `seq` ()


-- | the helpers that the entry names; they are generated before it
asking :: Info -> CloneId -> CG ()
asking info root =
  do  -- E2 step 7: the decoders of the incoming ports, which fmn_main names
      forM_ [ t | SPort False _ t <- iMgrs info ] (\t -> helper (HPortDecW t))
      -- E3b: and the decoder of the flags, which fmn_app_start names
      forM_ (workerFlags info root) (\t -> helper (HPortDecW t))


-- | the entry and the end of the program
ending :: Info -> CloneId -> [MDef] -> [MDef] -> Map.Map CloneId StaticData.Check -> CG ()
ending info root clones values staticChecks =
  do  -- T1c-1 review 1, S1: an MT program records the reference paths of all the globals after the last one is made
      -- (runtime/fmn_mt_cross.h fmn_mt_globals); they are made sticky at the first spawn (fmn_mt_stick_globals, T1c-2), and swept at
      -- the end (fmn_mt_unstick, below)
      rcInit <- gets gRc
      mtOn <- gets gMt
      let globalPaths = concatMap (\d -> refPaths (mdResult d) (globalName d)) values
          stickRoots = if mtOn && rcInit && not (null globalPaths) then Just (length globalPaths) else Nothing
      forM_ stickRoots (\n -> emit ("static fmn_ref fmn_mt_roots[" ++ show n ++ "];        /* T1c-1: the globals' reference paths (fmn_mt_cross.h) */"))
      emit "static void fmn_init(void) {"
      indented (forM_ values (\d -> emit (globalName d ++ " = " ++ valueName d ++ "();")))
      indented (StaticData.verifyChecks info clones staticChecks)     -- H22-2: FIRMIANA_CTE_VERIFY=1 (Firmiana.Mono.Cte)
      forM_ stickRoots (\n -> indented $
        do  forM_ (zip [0 :: Int ..] globalPaths) (\(i, p) -> emit ("fmn_mt_roots[" ++ show i ++ "] = " ++ p ++ ";"))
            emit ("fmn_mt_globals(fmn_mt_roots, " ++ show n ++ ");"))
      emit "}"
      emit ""
      settle
      modify' (\g -> g { gWhere = "" })        -- the program shape is not inside a clone
      restart
      initFn <- workerInit info root
      -- E1 step 3: the typed stepper (D-fx-3 amended), after everything else
      let step = programShape (Just root) (iClones info) >>= shStep
      forM_ step (stepperSection info)
      -- E3a, E3b: a program with ports or flags gets the host's entry `fmn_app_start` (D11), and its main reads the flags and starts
      -- the runner (or the host's FMN_HOST_MAIN); every other program keeps the text it had
      let flagsT = workerFlags info root
          host = hasPorts info || flagsT /= Nothing
          runner = host && (Io.runnerUsed (flagsT /= Nothing) (outPorts info) || Stdin.runnerInputUsed (inPorts info))     -- IO-b, IO-c: the runner's conventions (runtime/fmn_runner.h)
          ioUsed = Io.usesIo clones || runner        -- IO-a (runtime/fmn_io.h)
      case (initFn, step) of
        (Just d, Just (ud, _)) | host -> appStart info d ud flagsT
        (_, Nothing) | flagsT /= Nothing -> () <$ failWith "internal: a worker with flags needs the typed stepper"
        _ -> return ()
      forM_ (VDom.staticViewOf (iClones info) root) (\vd -> mapM_ emit (StaticPage.definitions (globalName vd)))     -- COMPAT-a
      emit "static int fmn_main(void) {"
      indented $
        do  rcMode <- gets gRc
            emit "fmn_init();"
            when ioUsed (emit "fmn_io_setup();                          /* IO-a: SIGPIPE ends the program with 141 (fmn_io.h) */")
            case initFn of
              Just d
                | Just (ud, _) <- step, host -> hostMain info ud flagsT runner
                | Just (ud, _) <- step -> stepperMain info d ud
                | rcMode && refClass (mdResult d) ->
                    do  emit (classType (mdResult d) ++ " fmn_res = " ++ functionName d ++ "(0);")
                        mapM_ (\p -> emit ("fmn_drop(" ++ p ++ ");")) (refPaths (mdResult d) "fmn_res")
                | otherwise -> emit ("(void)" ++ functionName d ++ "(0);")
              Nothing -> return ()
            -- DOM-a: a static view (main : Html msg) prints its HTML (runtime/fmn_vdom.h); in a page it is drawn (Firmiana.Mono.StaticPage)
            forM_ (VDom.staticViewOf (iClones info) root) (\vd -> mapM_ emit (StaticPage.mainCall (globalName vd)))
            -- the global values hold one count each for ever: they are dropped only for the checks of the test builds
            when rcMode $
              do  emit "#if defined(FMN_DROP_ALL) || defined(FMN_STATS)"
                  -- LAZY-1a: the cycles through a global's own Lazy cell are cut first (runtime/fmn_lazy.h); the lines are kept only in a
                  -- program that uses Lazy (`lazyMark`)
                  unless (null values) $
                    do  forM_ values (\d -> mapM_ (\p -> emit (lazyMark ++ "fmn_lazy_sever_root(" ++ p ++ ");")) (refPaths (mdResult d) (globalName d)))
                        emit (lazyMark ++ "fmn_lazy_sever_run();")
                  unless mtOn (forM_ values (\d -> mapM_ (\p -> emit ("fmn_drop(" ++ p ++ ");")) (refPaths (mdResult d) (globalName d))))
                  emit "#endif"
            when rcMode (emit "/* PK_RELEASE */")
            -- T1c-1 review 1, S1: in an MT program the globals are swept (fmn_mt_unstick) after everything else that may hold a part
            -- of them has let go (the string cache of PK_RELEASE included): a sticky node freed earlier would be dropped again
            forM_ stickRoots (\n ->
              do  emit "#if defined(FMN_DROP_ALL) || defined(FMN_STATS)"
                  emit ("fmn_mt_unstick(fmn_mt_roots, " ++ show n ++ ");")
                  emit "#endif")
            emit "#if defined(FMN_DROP_ALL) || defined(FMN_STATS)"
            emit "if (fmn_shutdown() != 0) return 3;"
            emit "#endif"
            -- H16 W7a: programs with unboxed results fill the unused reference slots with the counted sentinel `fmn_nul0`: its count must be back at
            -- FMN_IMMORTAL when the program has freed everything (-DFMN_UNBOX_CHECK; the test builds)
            when (rcMode && any (\d -> workerSuffix `List.isSuffixOf` mdName d) clones) $
              do  emit "#ifdef FMN_UNBOX_CHECK"
                  emit "if (fmn_live_objects == 0 && fmn_nul0.rc != FMN_IMMORTAL) { fprintf(stderr, \"FMN_UNBOX_CHECK: the count of the sentinel drifted by %ld\\n\", (long)fmn_nul0.rc - (long)FMN_IMMORTAL); return 3; }"
                  emit "#endif"
            emit (if ioUsed then "return fmn_io_status();                 /* IO-a: the code of Cli.exit, else 0 */" else "return 0;")
      emit "}"
      emit ""
      emit (if ioUsed
              then "int main(int argc, char **argv) { fmn_io_args(argc, argv); return fmn_run_main(fmn_main); }       /* IO-b: argv (fmn_io.h); on a big stack (fmn_rt.h, S6) */"
              else "int main(void) { return fmn_run_main(fmn_main); }       /* on a big stack (fmn_rt.h, S6) */")
      loosely


-- | LAZY-1a: the prefix of the generated lines that only a program that uses Lazy keeps (the cut of the global cycles)
lazyMark :: String
lazyMark = "/*LAZY*/ "
