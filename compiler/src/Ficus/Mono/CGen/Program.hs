{-# OPTIONS_GHC -Wall -Werror=missing-fields #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen.Program
  ( generate
  , generateWith
  , generateFor
  )
  where


-- Ficus.Mono.CGen: program assembly: the C file of a Mono program.


import Control.Monad (forM_, unless, when)
import Control.Monad.State.Strict (execState, gets, modify')
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import qualified Ficus.DevBuild as DevBuild
import qualified Ficus.Mono.LeafInline as LeafInline
import qualified Ficus.Mono.Erase as Erase
import qualified Ficus.Mono.Extern as MonoExtern
import qualified Ficus.Mono.ExternAsync as ExternAsync
import qualified Ficus.Mono.FfiBuilderCheck as FfiBuilderCheck
import qualified Ficus.Mono.Loop as Loop
import qualified Ficus.Mono.FfiLoop as FfiLoop
import qualified Ficus.Mono.Stdin as Stdin
import qualified Ficus.Mono.ExternTask as ExternTask
import qualified Ficus.Mono.FileSystem as FileSystem
import qualified Ficus.Mono.Io as Io
import qualified Ficus.Mono.WebMisc as WebMisc
import qualified Ficus.Mono.MtExit as MtExit
import qualified Ficus.Mono.MtMode as MtMode
import qualified Ficus.Mono.VecView as VecView
import qualified Ficus.Mono.MtSelect as MtSelect
import qualified Ficus.Mono.MtSched as MtSched
import qualified Ficus.Mono.MtSites as MtSites
import Ficus.Mono.CRuntime (bytesRuntime, closureRuntime, closureRuntimeMt, fdlibmRuntime, ffiRuntime, ffiRuntimeMt, ffiVecRuntime, ffiVecRuntimeMt, jsArrayRuntime, jsArrayRuntimeMt, jsonRuntime, listRuntime, platformRuntime, portsRuntime, prelude, preludeMt, schedRuntime, regexRuntime, vdomRuntime, vdomDiffRuntime, vdomDiffRuntimeMt, sizedRuntime, sortRuntime, sortRuntimeMt, stringRuntime, stringRuntimeMt, vectorRuntime, vectorRuntimeMt, vectorViewRuntime)
import Ficus.Mono.Program (Shape(..), programShape)
import Ficus.Mono.ManagerOrder (Entry)
import Ficus.Mono.ManagerTable (Slot(..), managerSlots, mapPairs)
import Ficus.Mono.Concurrent (concRuntime, concRuntimeMt, concUsed, patchSched)
import Ficus.Mono.Lazy (lazyRuntime, lazyRuntimeMt, lazyUsed)
import Ficus.Mono.Cell (cellRuntime, cellUsed)
import Ficus.Mono.WasmHost (hostRuntime, hostUsed)
import qualified Ficus.Mono.HostApi as HostApi
import Ficus.Mono.WebHttp (httpRuntime, httpUsed)
import Ficus.Mono.WebFile (fileRuntimeFor)
import qualified Ficus.Mono.VDom as VDom
import qualified Ficus.Mono.BrowserProgram as BrowserProgram
import qualified Ficus.Mono.StaticPage as StaticPage
import qualified Ficus.Mono.BrowserFx as BrowserFx
import Ficus.Mono.Free (captures, refClass)
import Ficus.Mono.Ir
import Ficus.Mono.Layout
import Ficus.Mono.Unbox (workerSuffix)
import qualified Ficus.Mono.Derived as Derived
import qualified Ficus.Mono.StrideGuardCheck as StrideGuardCheck
import qualified Ficus.Mono.Sized as Sized
import qualified Ficus.Mono.CaseSwitch as CaseSwitch

import Ficus.Mono.CGen.Base (G(..), CG, Info(..), emit, settle, loosely, indented, failWith, isFunction, siteMark, HKey(..), helperMark, helper, isJustV)
import Ficus.Mono.CGen.CText (constText, functionName, globalName, valueName, signature, staticString)
import Ficus.Mono.CGen.Structs (structsOf, allObjects, structDef)
import Ficus.Mono.CGen.Values (allocSitesOn, siteBlock)
import Ficus.Mono.CGen.VectorHelpers (vecDescDef)
import Ficus.Mono.CGen.Closures (closureSection)
import Ficus.Mono.CGen.Helpers (genHelpers)
import Ficus.Mono.CGen.Functions (genFunction, genValue)
import qualified Ficus.Mono.CGen.StaticData as StaticData
import qualified Ficus.Mono.CGen.Pieces as Pieces
import Ficus.Mono.CGen.Pieces (CText(..), Piece(..))
import qualified Ficus.Mono.CGen.ReplayStub as ReplayStub
import qualified Ficus.Mono.CGen.ClosureRet as ClosureRet
import qualified Ficus.Mono.CGen.ClosureSlots as ClosureSlots
import Ficus.Mono.CGen.Entry (workerInit, stepperSection, stepperMain, appStart, hostMain, outPorts, inPorts, hasPorts, workerFlags)



-- ENTRY


-- | the C text of a program, or the messages
generate :: Bool -> MProgram -> Either [String] CText
generate = generateWith []


-- | E2: with the order of the effect managers of Elm's JS output (Ficus.Mono.ManagerOrder; Make computes it when the program has managers)
generateWith :: [Entry] -> Bool -> MProgram -> Either [String] CText
generateWith = generateFor True


-- | T1c-2: `native` says the build may run threads (a native executable, C file or .gui; not WASM): such a program is an MT
-- program when it reaches Concurrent.spawn (Ficus.Mono.MtSelect)
generateFor :: Bool -> [Entry] -> Bool -> MProgram -> Either [String] CText
generateFor native order rcMode program =
  let mt = MtSelect.select native program in
  case mpMain program of
    Nothing -> Left [ "internal: no main" ]
    Just root ->
      let
        clones = mpClones program
        caps = captures clones
        byId0 = Map.fromList [ (mdClone d, d) | d <- clones ]
        mgrs = managerSlots order byId0 root
        info = Info byId0 caps (mpUnions program)
                    (Set.fromList (allObjects clones)) (Set.fromList (structsOf clones)) mgrs (mapPairs clones) (mpMembers program)
                    (mpDerived program) (mpOwnMembers program) (BrowserProgram.viewOf byId0 root)
                    (BrowserProgram.extraOf BrowserProgram.urlChangeId byId0 root, BrowserProgram.extraOf BrowserProgram.urlRequestId byId0 root) (mpUnique program) (Erase.repsOf (Map.union (Sized.sizedEnums (mpUnions program)) (Map.map usEnum (mpUnions program))) (mpUnions program)) (if rcMode then mpGuards program else Map.empty)
                    strided (StrideGuardCheck.strideCopies program)
                    (mpSlots program)
                    -- GG-1 rule 1: the fast loops F of the stride guards (the loop as it is runs when F does not)
                    (LeafInline.hotLeaves clones (mpMain program) [ Maybe.maybeToList (mdBody f) | (_, f) <- Map.elems strided ])
        strided = if rcMode then Map.intersectionWith (,) (mpStrides program) (StrideGuardCheck.strideFastDefs program caps) else Map.empty
        -- by name: gFast and gMt are both Bool (RANGE-3 review, N1), and a field left out is an error (see the top)
        g0 = G { gOut = [], gDone = [], gWords = Pieces.noWords, gIndent = 0, gTmp = 0, gErrors = [], gSelf = Nothing, gSelfParams = [], gLooped = False, gWhere = ""
               , gHelpers = Map.empty, gPending = [], gProtos = [], gExtraObjs = Set.empty, gExtraStructs = Set.empty, gNullary = Set.empty
               , gRc = rcMode, gStrings = Map.empty, gVecDescs = Set.empty, gSite = "", gSiteTab = [], gSiteN = 0, gWhat = ""
               , gSwitch = False, gUniq = Set.empty, gDispatch = Nothing, gFast = False, gJumps = Map.empty, gMt = mt
               , gNames = Map.empty, gLive = Set.empty, gBlock = Set.empty, gRets = Map.empty, gSlots = Map.empty }
        final = execState (program' info root clones) g0
        -- CS-3: the searches below read digests of the C (Ficus.Mono.CGen.Pieces): `written`, of what the generator wrote, and `body`,
        -- of what is left of it with the lines that are put in here
        done = reverse (gDone final)
        digestOf known ps = Pieces.digest (List.foldl' Pieces.wordsOf known [ l | Loose l <- ps ]) (concatMap wholeOf ps)
        wholeOf p = case p of { Packed _ ls -> ls; Loose l -> Pieces.kept l }
        written = digestOf (gWords final) done
      in
      case reverse (gErrors final) of
        -- DOM-d: Browser.Events and Browser.Navigation need a page (their kernels use the browser program's runtime)
        [] | null (BrowserProgram.viewOf byId0 root), "fic_bx_" `List.isInfixOf` written ->
          Left [ "This program uses Browser.Events or Browser.Navigation, which need a page: main must be Browser.element, "
                 ++ "Browser.document or Browser.application (Browser.sandbox has no subscriptions or commands)." ]
        [] ->
          let extra = concatMap structDef (Set.toList (gExtraStructs final))
                      ++ map objectDef (Set.toList (gExtraObjs final)) ++ concatMap vecDescDef (Set.toList (gVecDescs final)) ++ reverse (gProtos final)
                      ++ [ "static fic_hdr fic_nul" ++ show t ++ " = { FIC_IMMORTAL, " ++ show t ++ "u, 0, 0 };" | t <- Set.toList (gNullary final), t > 1 ]
                      ++ [ staticString str i | (str, i) <- Map.toList (gStrings final) ]
              lazyOut = lazyUsed (digestOf (gWords final) [ p | p <- done, not (isLazyPiece p) ])
              -- COMPAT-FIX1 (1): a browser program without managers that still gets the scheduler (elm/file) keeps fic_sched.h's loop only
              pieces = if isJustV (iView info) && null (iMgrs info) then ReplayStub.dropStub usesSched pieces0 else pieces0
              body = if isJustV (iView info) && null (iMgrs info) then digestOf bodyWords pieces else body0
              (extraPiece, bodyWords) = Pieces.pack (gWords final) extra
              pieces0 = concatMap finished done
              finished p =
                case p of
                  Packed _ _ -> [p]
                  Loose l
                    | isLazyLine l -> [ Loose (unLazy l) | lazyOut ]
                    | l == helperMark -> [extraPiece]
                    | l == siteMark -> map Loose ((if mt then MtSites.siteBlockMt else siteBlock) (reverse (gSiteTab final)))
                    | l == CaseSwitch.pragmaMark -> map Loose (if gSwitch final then CaseSwitch.gccPragma else [])
                    | l == "  /* PK_RELEASE */" -> [ Loose "  fic_us_release();" | pkUsed ]
                    | otherwise -> [p]
              body0 = digestOf bodyWords pieces0
              isLazyPiece p = case p of { Loose l -> isLazyLine l; Packed _ _ -> False }
              isLazyLine l = lazyMark `List.isPrefixOf` dropWhile (== ' ') l
              unLazy l = let (ind, rest) = span (== ' ') l in ind ++ drop (length lazyMark) rest
              pkUsed = any (`List.isInfixOf` written) ["fic_pk_", "fic_us_slice("]     -- the position cache of the string kernels (fic_us_at)
              -- the closure runtime (words, apply functions) only for programs that use closures, the sort runtime for sorts
              usesSched = any (`List.isInfixOf` body0) ["fic_task_", "fic_bag_leaf", "fic_bag_batch", "fic_bag_map", "fic_mgr_def", "fic_file_"]     -- WEB-file: its tasks
              -- T1a: a program that calls a kernel of Concurrent gets the patched scheduler and runtime/fic_conc.h after it
              usesConc = usesSched && concUsed body
              -- T1c-3 review: an MT program with workers (runtime/fic_mt_work.h)
              mtConc = mt && usesConc
              schedText0 = if usesConc then either (\e -> "#error \"" ++ e ++ "\"\n") id (patchSched schedRuntime) ++ "\n" ++ MtMode.pick mt concRuntime concRuntimeMt else schedRuntime
              -- IO-a: a program that reaches a shim of runtime/fic_io.h gets it before the scheduler, whose loops stop at Cli.exit
              usesIoRt = Io.bodyUsesIo body
              schedText1 = if usesIoRt then either (\e -> "#error \"" ++ e ++ "\"\n") id (Io.patchSched schedText0) else schedText0
              -- WEB-misc: the binding of Bytes.getHostEndianness, only in programs that call it
              schedText2 = if WebMisc.bodyUsesEndian body then either (\e -> "#error \"" ++ e ++ "\"\n") id (WebMisc.patchSched schedText1) else schedText1
              schedText3 = if WebMisc.bodyUsesZone body then either (\e -> "#error \"" ++ e ++ "\"\n") id (WebMisc.patchZone schedText2) else schedText2
              -- FFI-e2: the hooks of an asynchronous extern task, last (the loop text of IO's patch is kept)
              -- IO-c: the poll wait of runtime/fic_loop.h (asynchronous extern tasks, the runner's stdin lines)
              usesLoopRt = FfiLoop.usesLoop body || mtConc     -- GUI-R4e: also every program with C FFI sources (fic_post, fic_ffi_watch); T1c-3: every MT program (the workers post to the loop thread)
              schedText4 = if usesLoopRt then either (\e -> "#error \"" ++ e ++ "\"\n") id (Loop.patchSched schedText3) else schedText3
              schedText5 = if ExternAsync.usesAsync body then either (\e -> "#error \"" ++ e ++ "\"\n") id (ExternAsync.patchSched schedText4) else schedText4
              -- DOM-d: the bindings of elm/browser's effect modules and navigation (Ficus.Mono.BrowserFx), only in programs that use them
              schedText6 = if BrowserFx.bodyUsesBrowserFx body then either (\e -> "#error \"" ++ e ++ "\"\n") id (BrowserFx.patchSched schedText5) else schedText5
              -- DOM-d: a browser program's event loop runs a replayed trace natively (FIC_DOM_EVENTS)
              schedText7 = if "fic_browser_" `List.isInfixOf` body then either (\e -> "#error \"" ++ e ++ "\"\n") id (BrowserFx.patchReplay schedText6) else schedText6
              -- GUI-R3a: a host binding that no host takes fails, only in programs that make one (Ficus.Mono.HostApi)
              schedText8 = if hostUsed body then either (\e -> "#error \"" ++ e ++ "\"\n") id (HostApi.patchSched schedText7) else schedText7
              -- T1c-2: an MT program with Concurrent's scheduler: the domain hooks of the owner check (Ficus.Mono.MtSched), last
              schedText = if mtConc then either (\e -> "#error \"" ++ e ++ "\"\n") id (MtSched.patchSched schedText8) else schedText8
              usesPorts = any (`List.isInfixOf` body) ["fic_app_start", "fic_port_in_def", "fic_port_out_def"]
              builderCheck = FfiBuilderCheck.patchBuilders (ExternAsync.usesAsync body)     -- R2 #4: the builders' thread check
              top =
                   ((if usesSched then "#define _POSIX_C_SOURCE 200809L      /* E2: the clock and the timers of runtime/fic_sched.h */\n" else "")
                    ++ (if rcMode then "#define FIC_RC 1\n" else "") ++ (if DevBuild.production () then "" else "#define FIC_DEV 1\n") ++ MtMode.mtDefine mt ++ MtExit.exitRuntime mtConc ++ MtMode.pick mt prelude preludeMt ++ "\n"     -- T1c-1, T1c-2: MT by the reachability of spawn
                    ++ (if MonoExtern.protoMarker `List.isInfixOf` body || usesIoRt then builderCheck (MtMode.pick mtConc ffiRuntime ffiRuntimeMt) ++ "\n" else "")     -- FFI-a1; IO-b: fic_io.h's strings
                    ++ (if MonoExtern.userExterns body then builderCheck (MtMode.pick mtConc ffiVecRuntime ffiVecRuntimeMt) ++ "\n" else "")     -- FFI-b
                    ++ (if MonoExtern.userExterns body || FileSystem.bodyUsesFs body || Stdin.bodyUsesStdin body then builderCheck FileSystem.ffiBytesRuntime ++ "\n" else "")     -- IO-d: FFI-D2's Bytes row
                    ++ (if FileSystem.bodyUsesFs body then MtMode.pick mtConc FileSystem.fsRuntime FileSystem.fsRuntimeMt ++ "\n" else "")     -- IO-d: FileSystem's shims
                    ++ (if "fic_hash_" `List.isInfixOf` body then Derived.hashRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_vector_", "FIC_VECTOR_"] then MtMode.pick mt vectorRuntime vectorRuntimeMt ++ "\n" else "")
                    ++ (if "fic_list_reverse" `List.isInfixOf` body then listRuntime ++ "\n" else "")     -- RT-PERF2 4
                    ++ (if VecView.viewRuntimeUsed body then vectorViewRuntime ++ "\n" else "")     -- H22-8, after the Vector runtime
                    ++ (if any (`List.isInfixOf` body) ["fic_word", "fic_task_", "fic_bag_leaf", "fic_bag_batch", "fic_bag_map", "fic_mgr_def", "fic_port_", "fic_ja_", "fic_us_", "fic_pk_", "fic_json_", "fic_jd_", "fic_bytes_", "fic_re_", "fic_vsort", "fic_vdom_", "fic_file_", "fic_lazy_"] then MtMode.pick mt closureRuntime closureRuntimeMt ++ "\n" else "")
                    ++ (if lazyUsed body then MtMode.pick mt lazyRuntime lazyRuntimeMt ++ "\n" else "")     -- LAZY-1a: the cells of Lazy, after the closure runtime
                    ++ (if cellUsed body then cellRuntime ++ "\n" else "")     -- T5-rules4: the write of Kernel.IORef
                    ++ (if "fic_vsort" `List.isInfixOf` body then MtMode.pick mt sortRuntime sortRuntimeMt ++ "\n" else "")
                    ++ (if "fic_fd_" `List.isInfixOf` body then fdlibmRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_sz_", "FIC_SZ_"] then sizedRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_ja_", "fic_json_", "fic_jd_", "fic_port_", "fic_vdom_", "fic_file_"] then MtMode.pick mt jsArrayRuntime jsArrayRuntimeMt ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_us_", "fic_pk_", "fic_json_", "fic_jd_", "fic_port_", "fic_bytes_", "fic_re_", "fic_vdom_", "fic_file_"] then MtMode.pick mt stringRuntime stringRuntimeMt ++ "\n" else "")
                    -- the kernels of elm/json and elm/bytes, after the runtimes they are written with
                    ++ (if any (`List.isInfixOf` body) ["fic_json_", "fic_jd_", "fic_port_", "fic_vdom_", "fic_file_"] then jsonRuntime ++ "\n" else "")     -- WEB-file: descriptions are JSON
                    ++ (if "fic_bytes_" `List.isInfixOf` body then bytesRuntime ++ "\n" else "")
                    ++ (if "fic_re_" `List.isInfixOf` body then regexRuntime ++ "\n" else "")
                    ++ (if "fic_vdom_" `List.isInfixOf` body then vdomRuntime ++ "\n" else "")     -- DOM-a
                    ++ (if "fic_browser_" `List.isInfixOf` body then MtMode.pick mt vdomDiffRuntime vdomDiffRuntimeMt ++ "\n" else "")     -- DOM-b
                    ++ (if WebMisc.bodyUsesUrl body then WebMisc.urlRuntime ++ "\n" else "")     -- WEB-misc
                    ++ (if any (`List.isInfixOf` body) ["fic_bag_", "fic_app_model"] then platformRuntime ++ "\n" else "")
                    -- E2: the scheduler and the dispatch, only for programs that use a task, a bag or a manager
                    -- E3a: in a program with ports or flags, fic_sched.h's E2 section of the ports (under FIC_TAG_JNULL) is replaced by
                    -- runtime/fic_ports.h, so it is skipped; fic_sched.h itself is unchanged, and so is the C of every other program
                    ++ ExternTask.runtimeBefore body usesPorts     -- FFI-e1
                    ++ (if usesIoRt then MtMode.pick mtConc Io.ioRuntime Io.ioRuntimeMt ++ "\n" else "")     -- IO-a
                    ++ (if usesSched && usesLoopRt then Loop.loopRuntime ++ "\n" ++ FfiLoop.ffiLoopRuntime body else "")     -- IO-c; GUI-R4e
                    ++ (if usesSched then (if usesPorts then "#undef FIC_TAG_JNULL          /* E3a: the ports are in fic_ports.h */\n" else "")
                                          ++ schedText ++ "\n"
                                          ++ (if hostUsed body then hostRuntime ++ "\n" else "")     -- W2b: the host binding
                                          ++ (if httpUsed body then httpRuntime ++ "\n" else "")     -- WEB-http: elm/http's binding
                                          ++ fileRuntimeFor body     -- WEB-file: elm/file's values and bindings (Http alone: a stub)
                                          ++ (if BrowserFx.bodyUsesBrowserFx body then BrowserFx.browserFxRuntime ++ "\n" else "")     -- DOM-d
                                          ++ (if usesPorts then "#define FIC_TAG_JNULL  0xFFE0u\n" else "") else "")
                    -- E3a, E3b: the host interface of ports and flags (its port part needs the scheduler, above)
                    ++ (if usesPorts then portsRuntime ++ "\n" else "")
                    ++ (if usesPorts && any (`List.isInfixOf` body) ["fic_runner_flags()", "fic_runner_exit_port()", "fic_runner_input()"] then Io.runnerRuntime ++ "\n" else "")     -- IO-b
                    ++ Stdin.runnerInputRuntime body     -- IO-c: `port input`
                    ++ ExternAsync.runtimePre body                 -- FFI-e2
                    ++ ExternTask.runtimeAfterWith mtConc (ExternAsync.runtimeMid body) body usesPorts      -- FFI-e1 (FFI-e2: the thread check)
                    ++ ExternAsync.runtimeAfter mtConc body               -- FFI-e2
                    ++ (if Stdin.bodyUsesStdin body then Stdin.stdinRuntime ++ "\n" else "")     -- IO-c: Console's reads
                    ++ "\n")
          in Right (CText top pieces (top ++ body))
        errs -> Left errs


program' :: Info -> CloneId -> [MDef] -> CG ()
program' info root clones =
  do  emit "/* generated by the Ficus compiler (stage iii, slice 3b): do not edit */"
      when allocSitesOn (emit siteMark)
      loosely
      emit ""
      mapM_ emit (concatMap structDef (structsOf clones))
      mapM_ emit (map objectDef (allObjects clones))
      emit ""
      let funs = [ d | d <- clones, mdClone d /= root, isFunction d ]
      let allValues = [ d | d <- clones, mdClone d /= root, not (isFunction d), Nothing <- [constText info d] ]     -- FIX3: a constant has no global
      -- H22-2: values whose body is a closed residual are static C data (Ficus.Mono.CGen.StaticData): a global initialised in C, no
      -- initialiser, no count to drop at the end
      let statics = StaticData.staticIds info root clones
          values = [ d | d <- allValues, not (Map.member (mdClone d) statics) ]
      forM_ funs (\d -> emit (signature info d ++ ";"))
      forM_ allValues (\d -> emit ("static " ++ classType (mdResult d) ++ " " ++ globalName d ++ ";"))
      forM_ values (\d -> emit ("static " ++ classType (mdResult d) ++ " " ++ valueName d ++ "(void);"))
      emit ""
      settle
      emit helperMark
      emit CaseSwitch.pragmaMark
      loosely
      let closures = StaticData.staticClosureClones info statics clones
      -- CLO-RET: decided before any closure or call is written
      let rets = ClosureRet.signatures (iClones info) closures clones
      modify' (\g -> g { gRets = rets, gSlots = ClosureSlots.signatures info (Map.size rets) closures })
      closureSection info closures
      staticChecks <- StaticData.staticSection info clones statics
      settle
      forM_ funs (\d -> genFunction info d >> settle)
      forM_ values (\d -> genValue info d >> settle)
      -- E2 step 7: the decoders of the incoming ports, which fic_main names (helpers are generated here, before it)
      forM_ [ t | SPort False _ t <- iMgrs info ] (\t -> helper (HPortDecW t))
      -- E3b: and the decoder of the flags, which fic_app_start names
      forM_ (workerFlags info root) (\t -> helper (HPortDecW t))
      genHelpers info
      -- T1c-1 review 1, S1: an MT program records the reference paths of all the globals after the last one is made
      -- (runtime/fic_mt_cross.h fic_mt_globals); they are made sticky at the first spawn (fic_mt_stick_globals, T1c-2), and swept at
      -- the end (fic_mt_unstick, below)
      rcInit <- gets gRc
      mtOn <- gets gMt
      let globalPaths = concatMap (\d -> refPaths (mdResult d) (globalName d)) values
          stickRoots = if mtOn && rcInit && not (null globalPaths) then Just (length globalPaths) else Nothing
      forM_ stickRoots (\n -> emit ("static fic_ref fic_mt_roots[" ++ show n ++ "];        /* T1c-1: the globals' reference paths (fic_mt_cross.h) */"))
      emit "static void fic_init(void) {"
      indented (forM_ values (\d -> emit (globalName d ++ " = " ++ valueName d ++ "();")))
      indented (StaticData.verifyChecks info clones staticChecks)     -- H22-2: FICUS_CTE_VERIFY=1 (Ficus.Mono.Cte)
      forM_ stickRoots (\n -> indented $
        do  forM_ (zip [0 :: Int ..] globalPaths) (\(i, p) -> emit ("fic_mt_roots[" ++ show i ++ "] = " ++ p ++ ";"))
            emit ("fic_mt_globals(fic_mt_roots, " ++ show n ++ ");"))
      emit "}"
      emit ""
      settle
      modify' (\g -> g { gWhere = "" })        -- the program shape is not inside a clone
      initFn <- workerInit info root
      -- E1 step 3: the typed stepper (D-fx-3 amended), after everything else so no temporary of the clones is renumbered
      let step = programShape (Just root) (iClones info) >>= shStep
      forM_ step (stepperSection info)
      -- E3a, E3b: a program with ports or flags gets the host's entry `fic_app_start` (D11), and its main reads the flags and starts
      -- the runner (or the host's FIC_HOST_MAIN); every other program keeps the text it had
      let flagsT = workerFlags info root
          host = hasPorts info || flagsT /= Nothing
          runner = host && (Io.runnerUsed (flagsT /= Nothing) (outPorts info) || Stdin.runnerInputUsed (inPorts info))     -- IO-b, IO-c: the runner's conventions (runtime/fic_runner.h)
          ioUsed = Io.usesIo clones || runner        -- IO-a (runtime/fic_io.h)
      case (initFn, step) of
        (Just d, Just (ud, _)) | host -> appStart info d ud flagsT
        (_, Nothing) | flagsT /= Nothing -> () <$ failWith "internal: a worker with flags needs the typed stepper"
        _ -> return ()
      forM_ (VDom.staticViewOf (iClones info) root) (\vd -> mapM_ emit (StaticPage.definitions (globalName vd)))     -- COMPAT-a
      emit "static int fic_main(void) {"
      indented $
        do  rcMode <- gets gRc
            emit "fic_init();"
            when ioUsed (emit "fic_io_setup();                          /* IO-a: SIGPIPE ends the program with 141 (fic_io.h) */")
            case initFn of
              Just d
                | Just (ud, _) <- step, host -> hostMain info ud flagsT runner
                | Just (ud, _) <- step -> stepperMain info d ud
                | rcMode && refClass (mdResult d) ->
                    do  emit (classType (mdResult d) ++ " fic_res = " ++ functionName d ++ "(0);")
                        mapM_ (\p -> emit ("fic_drop(" ++ p ++ ");")) (refPaths (mdResult d) "fic_res")
                | otherwise -> emit ("(void)" ++ functionName d ++ "(0);")
              Nothing -> return ()
            -- DOM-a: a static view (main : Html msg) prints its HTML (runtime/fic_vdom.h); in a page it is drawn (Ficus.Mono.StaticPage)
            forM_ (VDom.staticViewOf (iClones info) root) (\vd -> mapM_ emit (StaticPage.mainCall (globalName vd)))
            -- the global values hold one count each for ever: they are dropped only for the checks of the test builds
            when rcMode $
              do  emit "#if defined(FIC_DROP_ALL) || defined(FIC_STATS)"
                  -- LAZY-1a: the cycles through a global's own Lazy cell are cut first (runtime/fic_lazy.h); the lines are kept only in a
                  -- program that uses Lazy (`lazyMark`)
                  unless (null values) $
                    do  forM_ values (\d -> mapM_ (\p -> emit (lazyMark ++ "fic_lazy_sever_root(" ++ p ++ ");")) (refPaths (mdResult d) (globalName d)))
                        emit (lazyMark ++ "fic_lazy_sever_run();")
                  unless mtOn (forM_ values (\d -> mapM_ (\p -> emit ("fic_drop(" ++ p ++ ");")) (refPaths (mdResult d) (globalName d))))
                  emit "#endif"
            when rcMode (emit "/* PK_RELEASE */")
            -- T1c-1 review 1, S1: in an MT program the globals are swept (fic_mt_unstick) after everything else that may hold a part
            -- of them has let go (the string cache of PK_RELEASE included): a sticky node freed earlier would be dropped again
            forM_ stickRoots (\n ->
              do  emit "#if defined(FIC_DROP_ALL) || defined(FIC_STATS)"
                  emit ("fic_mt_unstick(fic_mt_roots, " ++ show n ++ ");")
                  emit "#endif")
            emit "#if defined(FIC_DROP_ALL) || defined(FIC_STATS)"
            emit "if (fic_shutdown() != 0) return 3;"
            emit "#endif"
            -- H16 W7a: programs with unboxed results fill the unused reference slots with the counted sentinel `fic_nul0`: its count must be back at
            -- FIC_IMMORTAL when the program has freed everything (-DFIC_UNBOX_CHECK; the test builds)
            when (rcMode && any (\d -> workerSuffix `List.isSuffixOf` mdName d) clones) $
              do  emit "#ifdef FIC_UNBOX_CHECK"
                  emit "if (fic_live_objects == 0 && fic_nul0.rc != FIC_IMMORTAL) { fprintf(stderr, \"FIC_UNBOX_CHECK: the count of the sentinel drifted by %ld\\n\", (long)fic_nul0.rc - (long)FIC_IMMORTAL); return 3; }"
                  emit "#endif"
            emit (if ioUsed then "return fic_io_status();                 /* IO-a: the code of Cli.exit, else 0 */" else "return 0;")
      emit "}"
      emit ""
      emit (if ioUsed
              then "int main(int argc, char **argv) { fic_io_args(argc, argv); return fic_run_main(fic_main); }       /* IO-b: argv (fic_io.h); on a big stack (fic_rt.h, S6) */"
              else "int main(void) { return fic_run_main(fic_main); }       /* on a big stack (fic_rt.h, S6) */")
      loosely


-- | LAZY-1a: the prefix of the generated lines that only a program that uses Lazy keeps (the cut of the global cycles)
lazyMark :: String
lazyMark = "/*LAZY*/ "
