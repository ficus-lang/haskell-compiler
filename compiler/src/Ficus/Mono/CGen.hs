{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen
  ( generate
  , generateWith
  )
  where


-- Ficus, stage (iii) slice 1b: Lower (minimal subset) and Generate.C in one step: a Mono program to a
-- C99 file (`elm make x.fic --output=x.c`).
--
--   * every clone is a C function (values: a global and an initialiser, run by `fic_init` in program order);
--   * lifted local functions get the variables they use from their owner as leading parameters;
--   * a self tail call is a loop (`for (;;) ... continue`), as Elm guarantees;
--   * expressions with statements (if, let, sequence) are emitted as statements into temporaries; arguments
--     that are not atoms are bound to temporaries in order, because C leaves the order of evaluation open
--     and Elm's is left to right;
--   * `Platform.worker`: `main` must be `Platform.worker { init = ... }`; C `main` runs `fic_init`, then
--     the init function, and ignores the result (commands are ignored, STAGE3-PLAN R9);
--   * without `--rc` there is no dup/drop (the output of the first slices, the oracle of stage iv). With it (gRc) the program
--     comes from Ficus.Mono.Rc: `MDup`/`MDrop`/`MOwn` become the counts, every expression yields an owned value, and the
--     places where the generator itself makes or consumes values (objects, struct boxes, closures) follow the same convention.


import Control.Monad (forM, forM_, when)
import Control.Monad.State.Strict (execState, gets, modify')
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Ficus.Mono.Extern as MonoExtern
import qualified Ficus.Mono.ExternAsync as ExternAsync
import qualified Ficus.Mono.FfiBuilderCheck as FfiBuilderCheck
import qualified Ficus.Mono.Loop as Loop
import qualified Ficus.Mono.Stdin as Stdin
import qualified Ficus.Mono.ExternTask as ExternTask
import qualified Ficus.Mono.FileSystem as FileSystem
import qualified Ficus.Mono.Io as Io
import qualified Ficus.Mono.WebMisc as WebMisc
import Ficus.Mono.CRuntime (bytesRuntime, closureRuntime, fdlibmRuntime, ffiRuntime, ffiVecRuntime, jsArrayRuntime, jsonRuntime, platformRuntime, portsRuntime, prelude, schedRuntime, regexRuntime, vdomRuntime, vdomDiffRuntime, sizedRuntime, sortRuntime, stringRuntime, vectorRuntime)
import Ficus.Mono.Program (Shape(..), programShape)
import Ficus.Mono.ManagerOrder (Entry)
import Ficus.Mono.ManagerTable (MgrEntry(..), Slot(..), MapPairs(..), managerSlots, mapPairs, mapCloneAt)
import Ficus.Mono.Concurrent (concRuntime, concUsed, patchSched)
import Ficus.Mono.WasmHost (hostRuntime, hostUsed)
import Ficus.Mono.Class
import qualified Ficus.Mono.VDom as VDom
import qualified Ficus.Mono.BrowserProgram as BrowserProgram
import qualified Ficus.Mono.StaticPage as StaticPage
import qualified Ficus.Mono.BrowserFx as BrowserFx
import Ficus.Mono.Free (captures, refClass)
import Ficus.Mono.Ir
import Ficus.Mono.Layout
import Ficus.Mono.Unbox (workerSuffix)
import qualified Ficus.Mono.PortDesc as PortDesc
import qualified Ficus.Mono.Derived as Derived
import qualified Ficus.Mono.CaseSwitch as CaseSwitch

import Ficus.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, failWith, fresh, isFunction, siteMark, HKey(..), helperMark, helper, clsOf, isJustV)
import Ficus.Mono.CGen.CText (constText, functionName, globalName, valueName, localName, signature, cloneComment, abiClass, wordSel, staticString, condText)
import Ficus.Mono.CGen.Structs (structsOf, allObjects, structDef)
import Ficus.Mono.CGen.Values (allocSitesOn, siteBlock, adaptOwn, unpackDrops, specCode, freeToken, dupVars, dropVars, dupVars', siteName)
import Ficus.Mono.CGen.VectorHelpers (vecDescDef)
import Ficus.Mono.CGen.Closures (closureClones, closureSection, closureValue)
import Ficus.Mono.CGen.Helpers (genHelpers)
import Ficus.Mono.CGen.Expr (genExpr, genCase)



-- ENTRY


-- | the C text of a program, or the messages
generate :: Bool -> MProgram -> Either [String] String
generate = generateWith []


-- | E2: with the order of the effect managers of Elm's JS output (Ficus.Mono.ManagerOrder; Make computes it when the program has managers)
generateWith :: [Entry] -> Bool -> MProgram -> Either [String] String
generateWith order rcMode program =
  case mpMain program of
    Nothing -> Left [ "internal: no main" ]
    Just root ->
      let
        clones = mpClones program
        byId0 = Map.fromList [ (mdClone d, d) | d <- clones ]
        mgrs = managerSlots order byId0 root
        info = Info byId0 (captures clones) (mpUnions program)
                    (Set.fromList (allObjects clones)) (Set.fromList (structsOf clones)) mgrs (mapPairs clones) (mpMembers program)
                    (mpDerived program) (mpOwnMembers program) (BrowserProgram.viewOf byId0 root)
                    (BrowserProgram.extraOf BrowserProgram.urlChangeId byId0 root, BrowserProgram.extraOf BrowserProgram.urlRequestId byId0 root)
        g0 = G [] 0 0 [] Nothing [] False "" Map.empty [] [] Set.empty Set.empty Set.empty rcMode Map.empty Set.empty "" [] 0 "" False
        final = execState (program' info root clones) g0
      in
      case reverse (gErrors final) of
        -- DOM-d: Browser.Events and Browser.Navigation need a page (their kernels use the browser program's runtime)
        [] | null (BrowserProgram.viewOf byId0 root), any (\l -> "fic_bx_" `List.isInfixOf` l) (gOut final) ->
          Left [ "This program uses Browser.Events or Browser.Navigation, which need a page: main must be Browser.element, "
                 ++ "Browser.document or Browser.application (Browser.sandbox has no subscriptions or commands)." ]
        [] ->
          let extra = concatMap structDef (Set.toList (gExtraStructs final))
                      ++ map objectDef (Set.toList (gExtraObjs final)) ++ concatMap vecDescDef (Set.toList (gVecDescs final)) ++ reverse (gProtos final)
                      ++ [ "static fic_hdr fic_nul" ++ show t ++ " = { FIC_IMMORTAL, " ++ show t ++ "u, 0, 0 };" | t <- Set.toList (gNullary final), t > 1 ]
                      ++ [ staticString str i | (str, i) <- Map.toList (gStrings final) ]
              body = unlines (concatMap (\l -> if l == helperMark then extra else if l == siteMark then siteBlock (reverse (gSiteTab final)) else if l == CaseSwitch.pragmaMark then (if gSwitch final then CaseSwitch.gccPragma else []) else if l == "  /* PK_RELEASE */" then [ "  fic_us_release();" | pkUsed ] else [l]) (reverse (gOut final)))
              pkUsed = any (\l -> any (`List.isInfixOf` l) ["fic_pk_", "fic_us_slice("]) (gOut final)     -- the position cache of the string kernels (fic_us_off)
              -- the closure runtime (words, apply functions) only for programs that use closures, the sort runtime for sorts
              usesSched = any (`List.isInfixOf` body) ["fic_task_", "fic_bag_leaf", "fic_bag_batch", "fic_bag_map", "fic_mgr_def"]
              -- T1a: a program that calls a kernel of Concurrent gets the patched scheduler and runtime/fic_conc.h after it
              usesConc = usesSched && concUsed body
              schedText0 = if usesConc then either (\e -> "#error \"" ++ e ++ "\"\n") id (patchSched schedRuntime) ++ "\n" ++ concRuntime else schedRuntime
              -- IO-a: a program that reaches a shim of runtime/fic_io.h gets it before the scheduler, whose loops stop at Cli.exit
              usesIoRt = Io.bodyUsesIo body
              schedText1 = if usesIoRt then either (\e -> "#error \"" ++ e ++ "\"\n") id (Io.patchSched schedText0) else schedText0
              -- WEB-misc: the binding of Bytes.getHostEndianness, only in programs that call it
              schedText2 = if WebMisc.bodyUsesEndian body then either (\e -> "#error \"" ++ e ++ "\"\n") id (WebMisc.patchSched schedText1) else schedText1
              schedText3 = if WebMisc.bodyUsesZone body then either (\e -> "#error \"" ++ e ++ "\"\n") id (WebMisc.patchZone schedText2) else schedText2
              -- FFI-e2: the hooks of an asynchronous extern task, last (the loop text of IO's patch is kept)
              -- IO-c: the poll wait of runtime/fic_loop.h (asynchronous extern tasks, the runner's stdin lines)
              usesLoopRt = Loop.usesLoop body
              schedText4 = if usesLoopRt then either (\e -> "#error \"" ++ e ++ "\"\n") id (Loop.patchSched schedText3) else schedText3
              schedText5 = if ExternAsync.usesAsync body then either (\e -> "#error \"" ++ e ++ "\"\n") id (ExternAsync.patchSched schedText4) else schedText4
              -- DOM-d: the bindings of elm/browser's effect modules and navigation (Ficus.Mono.BrowserFx), only in programs that use them
              schedText6 = if BrowserFx.bodyUsesBrowserFx body then either (\e -> "#error \"" ++ e ++ "\"\n") id (BrowserFx.patchSched schedText5) else schedText5
              -- DOM-d: a browser program's event loop runs a replayed trace natively (FIC_DOM_EVENTS)
              schedText = if "fic_browser_" `List.isInfixOf` body then either (\e -> "#error \"" ++ e ++ "\"\n") id (BrowserFx.patchReplay schedText6) else schedText6
              usesPorts = any (`List.isInfixOf` body) ["fic_app_start", "fic_port_in_def", "fic_port_out_def"]
              builderCheck = FfiBuilderCheck.patchBuilders (ExternAsync.usesAsync body)     -- R2 #4: the builders' thread check
          in Right ((if usesSched then "#define _POSIX_C_SOURCE 200809L      /* E2: the clock and the timers of runtime/fic_sched.h */\n" else "")
                    ++ (if rcMode then "#define FIC_RC 1\n" else "") ++ prelude ++ "\n"
                    ++ (if MonoExtern.protoMarker `List.isInfixOf` body || usesIoRt then builderCheck ffiRuntime ++ "\n" else "")     -- FFI-a1; IO-b: fic_io.h's strings
                    ++ (if MonoExtern.userExterns body then builderCheck ffiVecRuntime ++ "\n" else "")     -- FFI-b
                    ++ (if MonoExtern.userExterns body || FileSystem.bodyUsesFs body || Stdin.bodyUsesStdin body then builderCheck FileSystem.ffiBytesRuntime ++ "\n" else "")     -- IO-d: FFI-D2's Bytes row
                    ++ (if FileSystem.bodyUsesFs body then FileSystem.fsRuntime ++ "\n" else "")     -- IO-d: FileSystem's shims
                    ++ (if "fic_hash_" `List.isInfixOf` body then Derived.hashRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_vector_", "FIC_VECTOR_"] then vectorRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_word", "fic_task_", "fic_bag_leaf", "fic_bag_batch", "fic_bag_map", "fic_mgr_def", "fic_port_", "fic_ja_", "fic_us_", "fic_pk_", "fic_json_", "fic_jd_", "fic_bytes_", "fic_re_", "fic_vsort", "fic_vdom_"] then closureRuntime ++ "\n" else "")
                    ++ (if "fic_vsort" `List.isInfixOf` body then sortRuntime ++ "\n" else "")
                    ++ (if "fic_fd_" `List.isInfixOf` body then fdlibmRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_sz_", "FIC_SZ_"] then sizedRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_ja_", "fic_json_", "fic_jd_", "fic_port_", "fic_vdom_"] then jsArrayRuntime ++ "\n" else "")
                    ++ (if any (`List.isInfixOf` body) ["fic_us_", "fic_pk_", "fic_json_", "fic_jd_", "fic_port_", "fic_bytes_", "fic_re_", "fic_vdom_"] then stringRuntime ++ "\n" else "")
                    -- the kernels of elm/json and elm/bytes, after the runtimes they are written with
                    ++ (if any (`List.isInfixOf` body) ["fic_json_", "fic_jd_", "fic_port_", "fic_vdom_"] then jsonRuntime ++ "\n" else "")
                    ++ (if "fic_bytes_" `List.isInfixOf` body then bytesRuntime ++ "\n" else "")
                    ++ (if "fic_re_" `List.isInfixOf` body then regexRuntime ++ "\n" else "")
                    ++ (if "fic_vdom_" `List.isInfixOf` body then vdomRuntime ++ "\n" else "")     -- DOM-a
                    ++ (if "fic_browser_" `List.isInfixOf` body then vdomDiffRuntime ++ "\n" else "")     -- DOM-b
                    ++ (if WebMisc.bodyUsesUrl body then WebMisc.urlRuntime ++ "\n" else "")     -- WEB-misc
                    ++ (if any (`List.isInfixOf` body) ["fic_bag_", "fic_app_model"] then platformRuntime ++ "\n" else "")
                    -- E2: the scheduler and the dispatch, only for programs that use a task, a bag or a manager
                    -- E3a: in a program with ports or flags, fic_sched.h's E2 section of the ports (under FIC_TAG_JNULL) is replaced by
                    -- runtime/fic_ports.h, so it is skipped; fic_sched.h itself is unchanged, and so is the C of every other program
                    ++ ExternTask.runtimeBefore body usesPorts     -- FFI-e1
                    ++ (if usesIoRt then Io.ioRuntime ++ "\n" else "")     -- IO-a
                    ++ (if usesSched && usesLoopRt then Loop.loopRuntime ++ "\n" else "")     -- IO-c
                    ++ (if usesSched then (if usesPorts then "#undef FIC_TAG_JNULL          /* E3a: the ports are in fic_ports.h */\n" else "")
                                          ++ schedText ++ "\n"
                                          ++ (if hostUsed body then hostRuntime ++ "\n" else "")     -- W2b: the host binding
                                          ++ (if BrowserFx.bodyUsesBrowserFx body then BrowserFx.browserFxRuntime ++ "\n" else "")     -- DOM-d
                                          ++ (if usesPorts then "#define FIC_TAG_JNULL  0xFFE0u\n" else "") else "")
                    -- E3a, E3b: the host interface of ports and flags (its port part needs the scheduler, above)
                    ++ (if usesPorts then portsRuntime ++ "\n" else "")
                    ++ (if usesPorts && any (`List.isInfixOf` body) ["fic_runner_flags()", "fic_runner_exit_port()", "fic_runner_input()"] then Io.runnerRuntime ++ "\n" else "")     -- IO-b
                    ++ Stdin.runnerInputRuntime body     -- IO-c: `port input`
                    ++ ExternAsync.runtimePre body                 -- FFI-e2
                    ++ ExternTask.runtimeAfterWith (ExternAsync.runtimeMid body) body usesPorts      -- FFI-e1 (FFI-e2: the thread check)
                    ++ ExternAsync.runtimeAfter body               -- FFI-e2
                    ++ (if Stdin.bodyUsesStdin body then Stdin.stdinRuntime ++ "\n" else "")     -- IO-c: Console's reads
                    ++ "\n" ++ body)
        errs -> Left errs


program' :: Info -> CloneId -> [MDef] -> CG ()
program' info root clones =
  do  emit "/* generated by the Ficus compiler (stage iii, slice 3b): do not edit */"
      when allocSitesOn (emit siteMark)
      emit ""
      mapM_ emit (concatMap structDef (structsOf clones))
      mapM_ emit (map objectDef (allObjects clones))
      emit ""
      let funs = [ d | d <- clones, mdClone d /= root, isFunction d ]
      let values = [ d | d <- clones, mdClone d /= root, not (isFunction d), Nothing <- [constText info d] ]     -- FIX3: a constant has no global
      forM_ funs (\d -> emit (signature info d ++ ";"))
      forM_ values (\d -> emit ("static " ++ classType (mdResult d) ++ " " ++ globalName d ++ ";"))
      forM_ values (\d -> emit ("static " ++ classType (mdResult d) ++ " " ++ valueName d ++ "(void);"))
      emit ""
      emit helperMark
      emit CaseSwitch.pragmaMark
      closureSection info (closureClones info clones)
      forM_ funs (genFunction info)
      forM_ values (genValue info)
      -- E2 step 7: the decoders of the incoming ports, which fic_main names (helpers are generated here, before it)
      forM_ [ t | SPort False _ t <- iMgrs info ] (\t -> helper (HPortDecW t))
      -- E3b: and the decoder of the flags, which fic_app_start names
      forM_ (workerFlags info root) (\t -> helper (HPortDecW t))
      genHelpers info
      emit "static void fic_init(void) {"
      indented (forM_ values (\d -> emit (globalName d ++ " = " ++ valueName d ++ "();")))
      emit "}"
      emit ""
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
                  forM_ values (\d -> mapM_ (\p -> emit ("fic_drop(" ++ p ++ ");")) (refPaths (mdResult d) (globalName d)))
                  emit "#endif"
            when rcMode (emit "/* PK_RELEASE */")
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


-- main = Platform.worker { init = ... }
workerInit :: Info -> CloneId -> CG (Maybe MDef)
workerInit info root =
  case Map.lookup root (iClones info) >>= mdBody of
    Just (MExpr _ (MCall (MExpr _ (MKernel "elm/core:Platform.worker" _)) (MExpr _ (MGlobal i) : rest))) ->
      do  _ <- return rest                -- E2: the manager table is read by Ficus.Mono.ManagerTable (iMgrs)
          return (Map.lookup i (iClones info))
    _ | Just _ <- VDom.staticViewOf (iClones info) root -> return Nothing      -- DOM-a: a static view
    _ ->
      do  _ <- failWith "main is not `Platform.worker { init = \\flags -> ... }` (the only program shape supported in slice 1)"
          return Nothing



-- E1 STEP 3: THE TYPED STEPPER (docs/EFFECTS-DESIGN.md D-fx-3 amended; Ficus.Mono.Program)
--
-- The runtime owns one slot, `fic_app_model`, of the model's own class (a record is a struct by value, no box). `fic_app_step(msg)`
-- is Elm's `sendToApp`: it MOVES the model out of the slot into `update` (whose model parameter the borrow inference makes owned: the
-- seed), stores the model `update` returns, then calls `subscriptions` with the slot borrowed. No uncounted pointer to the model survives
-- a call, so every in-place update in `update` sees the true count. The commands and subscriptions are dropped until the scheduler
-- dispatches them (E2). FIC_STATS adds a line with the counters (in place, copied, vector copies, reuse misses) between the
-- stepper's entry and exit. FIC_STEP_TEST=n (test builds, G17b) runs n steps after `init` with the message FIC_STEP_TEST_MSG (default
-- 0: the first constructor of a message type of a scalar class).


-- the model slot, `fic_app_subscriptions` and `fic_app_step`
stepperSection :: Info -> (MDef, MDef) -> CG ()
stepperSection info (ud, sd) =
  do  rcMode <- gets gRc
      let fx = not (null (iMgrs info))
      let caps = Map.findWithDefault [] (mdClone ud) (iCaptured info) ++ Map.findWithDefault [] (mdClone sd) (iCaptured info)
      when (not (null caps)) (() <$ failWith "internal: the update or subscriptions of the program captures variables")
      case (mdParams ud, paramOwns ud, mdParams sd, paramOwns sd, mdResult ud) of
        ([(_, msgC), (_, modelC)], [msgOwn, modelOwn], [(_, subModelC)], [subOwn], CStruct [resModelC, cmdC]) | subModelC == modelC ->
          do  emit ("/* E1: the model slot and the typed stepper (D-fx-3 amended) */")
              emit ("static " ++ classType modelC ++ " fic_app_model;")
              emit ""
              browserView info modelC
              -- subscriptions: the slot is borrowed (a count of its own when the parameter is owned)
              -- E2: with effect managers the result goes to the dispatch (fic_app_subs); without, E1's text exactly
              emit (if fx then "static fic_ref fic_app_subs(void) {" else "static void fic_app_subscriptions(void) {")
              indented $
                do  when (rcMode && subOwn == Owned) (dupVars' modelC "fic_app_model")
                    emit (classType (mdResult sd) ++ " fic_sub = " ++ functionName sd ++ "(fic_app_model);")
                    if fx then emit "return fic_sub;" else do { if rcMode then dropPaths (mdResult sd) "fic_sub" else emit "(void)fic_sub;"; emit "/* E2: the subscriptions go to the managers */" }
              emit "}"
              emit ""
              emit ("static FIC_UNUSED void fic_app_step(" ++ classType msgC ++ " fic_msg) {")
              indented $
                do  emit "#ifdef FIC_STATS"
                    emit "fic_model_enter();"
                    emit "#endif"
                    emit (classType modelC ++ " fic_m = fic_app_model;            /* moved out of the slot */")
                    emit (classType (mdResult ud) ++ " fic_r = " ++ functionName ud ++ "(fic_msg, fic_m);")
                    when (rcMode && modelOwn == Borrowed) (dropPaths modelC "fic_m")
                    when (rcMode && msgOwn == Borrowed) (dropPaths msgC "fic_msg")
                    m' <- adaptOwn resModelC modelC "fic_r.f0"
                    emit ("fic_app_model = " ++ m' ++ ";")
                    when (isJustV (iView info)) (emit "fic_browser_step();                    /* DOM-b: Elm's stepper (runtime/fic_vdom_diff.h) */")
                    if fx
                      then
                        do  emit "fic_ref fic_sub = fic_app_subs();"
                            emit "#ifdef FIC_STATS"
                            emit "fic_model_leave();"
                            emit "#endif"
                            emit "fic_platform_enqueue(fic_r.f1, fic_sub);      /* E2: _Platform_enqueueEffects */"
                      else
                        do  if rcMode then dropPaths cmdC "fic_r.f1" else return ()
                            emit "/* E2: the commands are dispatched */"
                            emit "fic_app_subscriptions();"
                            emit "#ifdef FIC_STATS"
                            emit "fic_model_leave();"
                            emit "#endif"
              emit "}"
              emit ""
              -- E2: sendToApp (the binding of Platform.sendToApp): the message as a closure word
              when fx $
                do  emit "static void fic_app_send(fic_word fic_w) {"
                    indented $
                      do  m <- adaptOwn (abiClass msgC) msgC ("fic_w" ++ wordSel msgC)
                          emit ("fic_app_step(" ++ m ++ ");")
                    emit "}"
                    emit ""
              -- DOM-c: the events' sendToApp (runtime/fic_vdom_event.h), with or without effect managers; without them an empty
              -- event loop, so that the WASM reactor parks fic_main there (runtime/fic_wasm_reactor.c) and the events find the model
              when (isJustV (iView info) && not fx) $
                do  emit "static void fic_sched_run(void) { fic_browser_replay(); }     /* DOM-c: the reactor parks here; natively the test replay */"
                    emit ""
              when (isJustV (iView info)) $
                do  emit "static void fic_browser_send(fic_word fic_w) {"
                    indented $
                      do  m <- adaptOwn (abiClass msgC) msgC ("fic_w" ++ wordSel msgC)
                          emit ("fic_app_step(" ++ m ++ ");")
                    emit "}"
                    emit ""
              browserUrl info msgC
        _ -> () <$ failWith "internal: the update or subscriptions of the program has an unexpected shape"
  where
    dropPaths c v = mapM_ (\p -> emit ("fic_drop(" ++ p ++ ");")) (refPaths c v)


-- DOM-b: `fic_browser_view`, the view of the model slot (borrowed; a count of its own when the parameter is owned), for
-- runtime/fic_vdom_diff.h
browserView :: Info -> Class -> CG ()
browserView info modelC =
  case iView info of
    Nothing -> return ()
    Just vd ->
      do  rcMode <- gets gRc
          case (mdParams vd, paramOwns vd) of
            ([(_, c)], [own]) | c == modelC ->
              do  emit "/* DOM-b: the view of a browser program (runtime/fic_vdom_diff.h); DOM-d: a document's view gives (title, body) */"
                  emit "static fic_ref fic_browser_view(void) {"
                  indented $
                    do  when (rcMode && own == Owned) (dupVars' modelC "fic_app_model")
                        case mdResult vd of
                          CStruct [CRef, CRef] ->
                            do  emit (classType (mdResult vd) ++ " fic_d = " ++ functionName vd ++ "(fic_app_model);")
                                emit "fic_browser_set_title(fic_d.f0);"
                                emit "return fic_d.f1;"
                          _ -> emit ("return " ++ functionName vd ++ "(fic_app_model);")
                  emit "}"
                  let kind = case (iUrl info, mdResult vd) of { ((Just _, Just _), _) -> "2"; (_, CStruct _) -> "1"; _ -> "0" }
                  emit ("static FIC_UNUSED int fic_browser_kind_of(void) { return " ++ kind ++ "; }     /* DOM-d: 0 sandbox or element, 1 document, 2 application */")
                  emit ""
            _ -> () <$ failWith "internal: the view of the browser program has an unexpected shape"


-- DOM-d: an application's onUrlChange (Elm's key()) and onUrlRequest sends, for runtime/fic_vdom_diff.h's pointers
browserUrl :: Info -> Class -> CG ()
browserUrl info msgC =
  case iUrl info of
    (Just uc, Just ur)
      | [(_, uc0)] <- mdParams uc, [(_, hc)] <- mdParams ur, [hOwn] <- paramOwns ur, hc == CRef ->
          do  rcMode <- gets gRc
              let caps = Map.findWithDefault [] (mdClone uc) (iCaptured info) ++ Map.findWithDefault [] (mdClone ur) (iCaptured info)
              when (not (null caps)) (() <$ failWith "internal: the URL functions of the application capture variables")
              emit "/* DOM-d: an application's URL functions (runtime/fic_vdom_diff.h) */"
              emit "static void fic_browser_url_change(void) {"
              indented $
                do  emit (classType (mdResult uc) ++ " fic_m = " ++ functionName uc ++ "((" ++ classType uc0 ++ ")0);")
                    m <- adaptOwn (mdResult uc) msgC "fic_m"
                    emit ("fic_app_step(" ++ m ++ ");")
              emit "}"
              emit "static void fic_browser_url_request(fic_ref fic_href) {"
              indented $
                do  emit (classType (mdResult ur) ++ " fic_m = " ++ functionName ur ++ "(fic_href);")
                    when (rcMode && hOwn == Borrowed) (emit "fic_drop(fic_href);")
                    m <- adaptOwn (mdResult ur) msgC "fic_m"
                    emit ("fic_app_step(" ++ m ++ ");")
              emit "}"
              emit ""
    (Nothing, Nothing) -> return ()
    _ -> () <$ failWith "internal: the URL functions of the application have an unexpected shape"


-- the part of `fic_main` from init to the end of the program's model
stepperMain :: Info -> MDef -> MDef -> CG ()
stepperMain info initD ud =
  do  ok <- stepperStart info initD ud "0"
      when ok (stepperRest info ud False)


-- init (with the flags expression given), the model slot, and with effect managers the table and the first dispatch
stepperStart :: Info -> MDef -> MDef -> String -> CG Bool
stepperStart info initD ud flagsArg =
  do  rcMode <- gets gRc
      let fx = not (null (iMgrs info))
      case (mdResult initD, mdParams ud) of
        (CStruct [resModelC, cmdC], [(_, _), (_, modelC)]) ->
          do  case iUrl info of
                (Just _, Just _) -> emit "fic_browser_url_change_fn = fic_browser_url_change; fic_browser_url_request_fn = fic_browser_url_request;   /* DOM-d: Elm's setup */"
                _ -> return ()
              emit (classType (mdResult initD) ++ " fic_res = " ++ functionName initD ++ "(" ++ flagsArg ++ ");")
              m <- adaptOwn resModelC modelC "fic_res.f0"
              emit ("fic_app_model = " ++ m ++ ";")
              when (isJustV (iView info)) (emit "fic_browser_start();                     /* DOM-b: the first draw (Elm's makeAnimator) */")
              if fx
                then
                  do  managerTable info
                      emit "fic_app_send_fn = fic_app_send;"
                      emit "fic_platform_setup();                    /* E2: _Platform_setupEffects */"
                      emit "fic_platform_enqueue(fic_res.f1, fic_app_subs());"
                else
                  do  when rcMode (mapM_ (\p -> emit ("fic_drop(" ++ p ++ ");")) (refPaths cmdC "fic_res.f1"))
                      emit "/* E2: the commands of init are dispatched */"
                      emit "fic_app_subscriptions();"
              return True
        _ -> False <$ failWith "internal: the init of the program does not return a pair"


-- from the test steps to the end of the program's model (host: a program with ports or flags, E3a)
stepperRest :: Info -> MDef -> Bool -> CG ()
stepperRest info ud host =
  do  rcMode <- gets gRc
      let fx = not (null (iMgrs info))
      case mdParams ud of
        [(_, msgC), (_, modelC)] ->
          do  emit "#ifdef FIC_STEP_TEST"
              if msgC `elem` [CI64, CF64, CU32, CEnum, CUnit]
                then
                  do  emit "#ifndef FIC_STEP_TEST_MSG"
                      emit "#define FIC_STEP_TEST_MSG 0"
                      emit "#endif"
                      emit ("{ long fic_i; for (fic_i = 0; fic_i < (long)(FIC_STEP_TEST); fic_i++) fic_app_step((" ++ classType msgC ++ ")(FIC_STEP_TEST_MSG)); }")
                else emit "#error \"FIC_STEP_TEST needs a message type of a scalar class\""
              emit "#endif"
              when (fx || isJustV (iView info)) (emit "fic_sched_run();                         /* E2: the event loop, until no source is left */")
              emit "#ifdef FIC_STATS"
              emit "fic_model_report();"
              emit "#endif"
              when fx (emit "fic_platform_teardown();                 /* E2: the effect state, so a counted program ends with nothing live */")
              when (host && hasPorts info) (emit "fic_ports_stop();                        /* E3a: the subscribers; later calls are FIC_E_STOPPED */")
              when (isJustV (iView info)) (emit "fic_browser_stop();                      /* DOM-b: the node drawn last */")
              when rcMode (mapM_ (\p -> emit ("fic_drop(" ++ p ++ ");")) (refPaths modelC "fic_app_model"))
        _ -> () <$ failWith "internal: the update of the program does not take two arguments"


-- E3a, E3b (docs/E3-PORTS-DESIGN.md D11): the host's entry. The flags (consumed; NULL is none given, JavaScript's undefined) are decoded
-- by the port decoder of their type (refused: Elm's crash 2 text and FIC_E_DECODE, init does not run), moved into init, then the
-- model slot, the manager table and the first dispatch, as `_Platform_initialize`. () flags are never read (Elm: `succeed ()`).
appStart :: Info -> MDef -> MDef -> Maybe MType -> CG ()
appStart info initD ud flagsT =
  do  rcMode <- gets gRc
      emit "/* E3a, E3b: the host's entry (docs/E3-PORTS-DESIGN.md D11, runtime/fic_ports_api.h) */"
      emit "int fic_app_start(fic_hv fic_flags) {"
      indented $
        do  emit "if (fic_app_started) { if (fic_flags != NULL) fic_hv_release(fic_flags); return fic_port_fail(FIC_E_INVALID, \"fic_app_start: the program has started already%s\", NULL); }"
            emit "fic_app_started = 1;"
            arg <-
              case flagsT of
                Nothing ->
                  do  emit "if (fic_flags != NULL) fic_hv_release(fic_flags);      /* () flags: Elm's decoder is `succeed ()` */"
                      return Nothing
                Just t ->
                  do  let c = clsOf info t
                          pc = case mdParams initD of { [(_, k)] -> k; _ -> c }
                      dec <- helper (HPortDecW t)
                      emit "fic_word fic_fw;"
                      emit ("int fic_rc = fic_flags_take(fic_flags, " ++ dec ++ ", " ++ PortDesc.cString (maybe "v" id (PortDesc.portDesc t)) ++ ", &fic_fw);")
                      emit "if (fic_rc != FIC_OK) return fic_rc;"
                      v <- adaptOwn (abiClass c) pc ("fic_fw" ++ wordSel c)
                      fv <- fresh "flags"
                      emit (classType pc ++ " " ++ fv ++ " = " ++ v ++ ";")
                      return (Just (fv, pc))
            ok <- stepperStart info initD ud (maybe "0" fst arg)
            -- the flags parameter of init when the inference borrows it: the decoded value is dropped here
            case (arg, paramOwns initD) of
              (Just (fv, pc), [Borrowed]) | ok && rcMode -> mapM_ (\p -> emit ("fic_drop(" ++ p ++ ");")) (refPaths pc fv)
              _ -> return ()
            emit "return FIC_OK;"
      emit "}"
      emit ""


-- E3a: `fic_main` of a program with ports or flags: the flags of FIC_FLAGS / FIC_FLAGS_FILE (none read for () flags), fic_app_start
-- (a failure prints its text, Elm's crash 2 for flags, and ends with 1), the test runner; or a host's FIC_HOST_MAIN (tests)
hostMain :: Info -> MDef -> Maybe MType -> Bool -> CG ()
hostMain info ud flagsT runner =
  do  emit "#ifdef FIC_HOST_MAIN"
      emit "{ extern int FIC_HOST_MAIN(void); int fic_hrc = FIC_HOST_MAIN(); if (fic_hrc != 0) return fic_hrc; }    /* a host program (tests): it calls fic_app_start */"
      emit "#else"
      emit ("if (fic_app_start(" ++ (if flagsT == Nothing then "NULL" else if runner then "fic_runner_flags()" else "fic_flags_env()") ++ ") != FIC_OK) { fflush(stdout); fprintf(stderr, \"%s\\n\", fic_port_error()); return 1; }")
      when (hasPorts info) (emit "fic_runner_start();                      /* E3a: the test runner: a printer on each outgoing port, then FIC_PORTS_IN */")
      when (runner && "exit" `elem` outPorts info) (emit "fic_runner_exit_port();                  /* IO-b: `port exit` ends the program (fic_runner.h) */")
      when (runner && Stdin.runnerInputUsed (inPorts info)) (emit "fic_runner_input();                      /* IO-c: stdin lines on `port input` (fic_runner.h) */")
      emit "#endif"
      stepperRest info ud True


-- | IO-b: the names of the outgoing ports
outPorts :: Info -> [String]
outPorts info = [ n | SPort True n _ <- iMgrs info ]


-- | IO-c: the names of the incoming ports
inPorts :: Info -> [String]
inPorts info = [ n | SPort False n _ <- iMgrs info ]


hasPorts :: Info -> Bool
hasPorts info = not (null [ () | SPort _ _ _ <- iMgrs info ])


-- the flags type of `main`'s worker (Spec.specWorker puts it in the kernel's key when it is not ())
workerFlags :: Info -> CloneId -> Maybe MType
workerFlags info root =
  case Map.lookup root (iClones info) >>= mdBody of
    Just (MExpr _ (MCall (MExpr _ (MKernel "elm/core:Platform.worker" key)) _)) -> PortDesc.flagsOfKey key
    _ -> Nothing


-- E2: the manager table (runtime/fic_sched.h `fic_mgr_def`), in Elm's order (Ficus.Mono.ManagerTable): init (a task, one count for the
-- table), onEffects, onSelfMsg and the map functions as closures (static: top level clones capture nothing)
managerTable :: Info -> CG ()
managerTable info =
  do  -- E2 step 7: for the Sub.map nodes over an incoming port, whether the inner message of each Sub.map pair is a reference
      when (not (null [ () | SPort False _ _ <- iMgrs info ])) $
        do  emit ("static const unsigned char fic_subpair_tab[] = { " ++ List.intercalate ", " ("0" : [ if abiClass a == CRef then "1" else "0" | (a, _) <- mpSub (iPairs info) ]) ++ " };")
            emit "fic_subpair_ref = fic_subpair_tab;"
      forM_ (zip [0 :: Int ..] (iMgrs info)) $ \(i, sl) ->
        case sl of
          SElm me -> elmManager i me
          SPort True name _ -> emit ("fic_port_out_def(" ++ show name ++ ");")
          SPort False name t ->
            do  dec <- helper (HPortDecW t)
                -- E3a: the description of the payload type, for Elm's error text of a refused value (runtime/fic_ports.h fic_pd_explain)
                emit ("fic_port_in_def(" ++ show name ++ ", " ++ dec ++ ", " ++ (if abiClass (clsOf info t) == CRef then "1" else "0") ++ ", "
                      ++ PortDesc.cString (maybe "v" id (PortDesc.portDesc t)) ++ ");")
  where
    elmManager i me =
      do  let n = show i
              clo d = closureValue info d
              arr nm ds pairs =
                if null ds || null pairs then return "NULL" else
                  do  vs <- mapM (\pr -> maybe (return "(fic_ref)0") clo (mapCloneAt ds pr)) pairs
                      emit ("static const fic_ref " ++ nm ++ "[] = { " ++ List.intercalate ", " vs ++ " };")
                      return nm
          initV <- genExpr info (MExpr CRef (MGlobal (mdClone (meInit me))))
          emit ("fic_ref fic_mi" ++ n ++ " = " ++ initV ++ ";")
          emit ("FIC_RC_DUP(fic_mi" ++ n ++ ");")
          eff <- clo (meOnEffects me)
          slf <- clo (meOnSelf me)
          cm <- arr ("fic_mcm" ++ n) (meCmdMaps me) (mpCmd (iPairs info))
          sm <- arr ("fic_msm" ++ n) (meSubMaps me) (mpSub (iPairs info))
          let stateRef = case mdParams (meOnEffects me) of { [] -> False; ps -> abiClass (snd (last ps)) == CRef }
              b x = if x then "1" else "0"
          emit ("fic_mgr_def(" ++ show (meHome me) ++ ", fic_mi" ++ n ++ ", " ++ eff ++ ", " ++ slf ++ ", " ++ cm ++ ", " ++ sm ++ ", "
                ++ b (meHasCmd me) ++ ", " ++ b (meHasSub me) ++ ", " ++ b stateRef ++ ");")


genFunction :: Info -> MDef -> CG ()
genFunction info d =
  do  modify' (\g -> g { gWhere = functionName d, gSite = siteName d })
      emit (cloneComment d)
      emit (signature info d ++ " {")
      when allocSitesOn (emit "  FIC_ENTER();")
      modify' (\g -> g { gSelf = Just (mdClone d), gSelfParams = map fst (mdParams d), gLooped = False })
      -- the body is generated first to know whether a loop is needed
      saved <- gets gOut
      savedIndent <- gets gIndent
      modify' (\g -> g { gOut = [], gIndent = savedIndent + 1 })
      let usedNames = maybe Set.empty usedLocals (mdBody d)
      forM_ (mdParams d) $ \(n, _) ->
        when (not (Set.member n usedNames)) (emit ("(void)" ++ localName n ++ ";"))
      case mdBody d of
        Just b -> genRet info b
        Nothing -> return ()
      body <- gets gOut
      looped <- gets gLooped
      modify' (\g -> g { gOut = saved, gIndent = savedIndent, gSelf = Nothing })
      if looped
        then
          do  emit "  for (;;) {"
              modify' (\g -> g { gOut = map ("  " ++) body ++ gOut g })
              emit "  }"
        else modify' (\g -> g { gOut = body ++ gOut g })
      emit "}"
      emit ""


genValue :: Info -> MDef -> CG ()
genValue info d =
  do  modify' (\g -> g { gWhere = valueName d, gSite = siteName d })
      emit (cloneComment d)
      emit ("static " ++ classType (mdResult d) ++ " " ++ valueName d ++ "(void) {")
      when allocSitesOn (emit "  FIC_ENTER();")
      modify' (\g -> g { gSelf = Nothing, gSelfParams = [], gLooped = False })
      indented (maybe (return ()) (genRet info) (mdBody d))
      emit "}"
      emit ""


-- statements that return the value of an expression; a self tail call becomes a jump to the loop start
genRet :: Info -> MExpr -> CG ()
genRet info e =
  case mNode e of
    MIf bs final -> genIfRet bs final
    MCase scrut bs -> genCase info (genRet info) scrut bs
    MDup vs b -> do { dupVars vs; genRet info b }
    MDrop vs b -> do { dropVars vs; genRet info b }
    MUnpack s c bs b -> do { unpackDrops s c bs; genRet info b }
    MSpec s fcs bs mt b -> do { specCode s fcs bs mt; genRet info b }
    MFreeTok t b -> do { freeToken t; genRet info b }
    MLetVal n v b ->
      do  v' <- genExpr info v
          emit (classType (mRep v) ++ " " ++ localName n ++ " = " ++ v' ++ ";")
          when (take 3 n == "_pv") (emit ("(void)" ++ localName n ++ ";"))
          genRet info b
    MSeq a b ->
      do  a' <- genExpr info a
          emit ("(void)(" ++ a' ++ ");")
          genRet info b
    MCall (MExpr _ (MGlobal c)) args ->
      do  self <- gets gSelf
          params <- gets gSelfParams
          if Just c == self && length args == length params
            then
              do  let pcls = maybe [] (map snd . mdParams) (Map.lookup c (iClones info))
                  let targets = pcls ++ map mRep (drop (length pcls) args)
              -- evaluate all arguments, in order, into temporaries before assigning any parameter (a value that is an expression
              -- must be computed now: a later argument may drop what it uses)
                  temps <- forM (zip3 args targets params) $ \(a, pc, p) ->
                    do  v <- genExpr info a >>= adaptOwn (mRep a) pc
                        t <- fresh "tail"
                        emit (classType pc ++ " " ++ t ++ " = " ++ v ++ ";")
                        return (p, t)
                  forM_ temps (\(p, t) -> emit (localName p ++ " = " ++ t ++ ";"))
                  emit "continue;"
                  modify' (\g -> g { gLooped = True })
            else plain
    _ -> plain
  where
    plain =
      do  v <- genExpr info e
          emit ("return " ++ v ++ ";")
    genIfRet [] final = genRet info final
    genIfRet ((c, b) : rest) final =
      do  c' <- genExpr info c
          emit ("if (" ++ condText c' ++ ") {")
          indented (genRet info b)
          emit "} else {"
          indented (genIfRet rest final)
          emit "}"


-- the names of the local variables an expression reads
usedLocals :: MExpr -> Set.Set String
usedLocals e =
  Set.unions ((case mNode e of { MLocal n -> Set.singleton n; _ -> Set.empty }) : map usedLocals (children e))
