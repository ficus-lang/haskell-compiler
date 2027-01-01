{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Entry
  ( workerInit
  , stepperSection
  , stepperMain
  , appStart
  , hostMain
  , outPorts
  , inPorts
  , hasPorts
  , workerFlags
  )
  where


-- Firmiana.Mono.CGen: program shapes and main: worker, stepper, browser, ports, the manager table.


import Control.Monad (forM_, when)
import Control.Monad.State.Strict (gets)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Firmiana.Mono.Stdin as Stdin
import Firmiana.Mono.ManagerTable (MgrEntry(..), Slot(..), MapPairs(..), mapCloneAt)
import Firmiana.Mono.Class
import qualified Firmiana.Mono.VDom as VDom
import qualified Firmiana.Mono.CGen.ReplayStub as ReplayStub
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout
import qualified Firmiana.Mono.PortDesc as PortDesc

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, failWith, fresh, HKey(..), helper, clsOf, isJustV)
import Firmiana.Mono.CGen.CText (functionName, abiClass, wordSel)
import Firmiana.Mono.CGen.Values (adaptOwn, dupVars')
import Firmiana.Mono.CGen.Closures (closureValue)
import Firmiana.Mono.CGen.Expr (genExpr)



-- main = Platform.worker { init = ... }
workerInit :: Info -> CloneId -> CG (Maybe MDef)
workerInit info root =
  case Map.lookup root (iClones info) >>= mdBody of
    Just (MExpr _ (MCall (MExpr _ (MKernel "elm/core:Platform.worker" _)) (MExpr _ (MGlobal i) : rest))) ->
      do  _ <- return rest                -- E2: the manager table is read by Firmiana.Mono.ManagerTable (iMgrs)
          return (Map.lookup i (iClones info))
    _ | Just _ <- VDom.staticViewOf (iClones info) root -> return Nothing      -- DOM-a: a static view
    _ ->
      do  _ <- failWith "main is not `Platform.worker { init = \\flags -> ... }` (the only program shape supported in slice 1)"
          return Nothing



-- E1 STEP 3: THE TYPED STEPPER (docs/EFFECTS-DESIGN.md D-fx-3 amended; Firmiana.Mono.Program)
--
-- The runtime owns one slot, `fmn_app_model`, of the model's own class (a record is a struct by value, no box). `fmn_app_step(msg)`
-- is Elm's `sendToApp`: it MOVES the model out of the slot into `update` (whose model parameter the borrow inference makes owned: the
-- seed), stores the model `update` returns, then calls `subscriptions` with the slot borrowed. No uncounted pointer to the model survives
-- a call, so every in-place update in `update` sees the true count. The commands and subscriptions are dropped until the scheduler
-- dispatches them (E2). FMN_STATS adds a line with the counters (in place, copied, vector copies, reuse misses) between the
-- stepper's entry and exit. FMN_STEP_TEST=n (test builds, G17b) runs n steps after `init` with the message FMN_STEP_TEST_MSG (default
-- 0: the first constructor of a message type of a scalar class).


-- the model slot, `fmn_app_subscriptions` and `fmn_app_step`
stepperSection :: Info -> (MDef, MDef) -> CG ()
stepperSection info (ud, sd) =
  do  rcMode <- gets gRc
      let fx = not (null (iMgrs info))
      let caps = Map.findWithDefault [] (mdClone ud) (iCaptured info) ++ Map.findWithDefault [] (mdClone sd) (iCaptured info)
      when (not (null caps)) (() <$ failWith "internal: the update or subscriptions of the program captures variables")
      case (mdParams ud, paramOwns ud, mdParams sd, paramOwns sd, mdResult ud) of
        ([(_, msgC), (_, modelC)], [msgOwn, modelOwn], [(_, subModelC)], [subOwn], CStruct [resModelC, cmdC]) | subModelC == modelC ->
          do  emit ("/* E1: the model slot and the typed stepper (D-fx-3 amended) */")
              emit ("static " ++ classType modelC ++ " fmn_app_model;")
              emit ""
              browserView info modelC
              -- subscriptions: the slot is borrowed (a count of its own when the parameter is owned)
              -- E2: with effect managers the result goes to the dispatch (fmn_app_subs); without, E1's text exactly
              emit (if fx then "static fmn_ref fmn_app_subs(void) {" else "static void fmn_app_subscriptions(void) {")
              indented $
                do  when (rcMode && subOwn == Owned) (dupVars' modelC "fmn_app_model")
                    emit (classType (mdResult sd) ++ " fmn_sub = " ++ functionName sd ++ "(fmn_app_model);")
                    if fx then emit "return fmn_sub;" else do { if rcMode then dropPaths (mdResult sd) "fmn_sub" else emit "(void)fmn_sub;"; emit "/* E2: the subscriptions go to the managers */" }
              emit "}"
              emit ""
              emit ("static FMN_UNUSED void fmn_app_step(" ++ classType msgC ++ " fmn_msg) {")
              indented $
                do  emit "#ifdef FMN_STATS"
                    emit "fmn_model_enter();"
                    emit "#endif"
                    emit (classType modelC ++ " fmn_m = fmn_app_model;            /* moved out of the slot */")
                    emit (classType (mdResult ud) ++ " fmn_r = " ++ functionName ud ++ "(fmn_msg, fmn_m);")
                    when (rcMode && modelOwn == Borrowed) (dropPaths modelC "fmn_m")
                    when (rcMode && msgOwn == Borrowed) (dropPaths msgC "fmn_msg")
                    m' <- adaptOwn resModelC modelC "fmn_r.f0"
                    emit ("fmn_app_model = " ++ m' ++ ";")
                    when (isJustV (iView info)) (emit "fmn_browser_step();                    /* DOM-b: Elm's stepper (runtime/fmn_vdom_diff.h) */")
                    if fx
                      then
                        do  emit "fmn_ref fmn_sub = fmn_app_subs();"
                            emit "#ifdef FMN_STATS"
                            emit "fmn_model_leave();"
                            emit "#endif"
                            emit "fmn_platform_enqueue(fmn_r.f1, fmn_sub);      /* E2: _Platform_enqueueEffects */"
                      else
                        do  if rcMode then dropPaths cmdC "fmn_r.f1" else return ()
                            emit "/* E2: the commands are dispatched */"
                            emit "fmn_app_subscriptions();"
                            emit "#ifdef FMN_STATS"
                            emit "fmn_model_leave();"
                            emit "#endif"
              emit "}"
              emit ""
              -- E2: sendToApp (the binding of Platform.sendToApp): the message as a closure word
              when fx $
                do  emit "static void fmn_app_send(fmn_word fmn_w) {"
                    indented $
                      do  m <- adaptOwn (abiClass msgC) msgC ("fmn_w" ++ wordSel msgC)
                          emit ("fmn_app_step(" ++ m ++ ");")
                    emit "}"
                    emit ""
              -- DOM-c: the events' sendToApp (runtime/fmn_vdom_event.h), with or without effect managers; without them an empty
              -- event loop, so that the WASM reactor parks fmn_main there (runtime/fmn_wasm_reactor.c) and the events find the model
              when (isJustV (iView info) && not fx) $
                do  emit ReplayStub.stubLine     -- COMPAT-FIX1: taken out again when the scheduler is in the program
                    emit ""
              when (isJustV (iView info)) $
                do  emit "static void fmn_browser_send(fmn_word fmn_w) {"
                    indented $
                      do  m <- adaptOwn (abiClass msgC) msgC ("fmn_w" ++ wordSel msgC)
                          emit ("fmn_app_step(" ++ m ++ ");")
                    emit "}"
                    emit ""
              browserUrl info msgC
        _ -> () <$ failWith "internal: the update or subscriptions of the program has an unexpected shape"
  where
    dropPaths c v = mapM_ (\p -> emit ("fmn_drop(" ++ p ++ ");")) (refPaths c v)


-- DOM-b: `fmn_browser_view`, the view of the model slot (borrowed; a count of its own when the parameter is owned), for
-- runtime/fmn_vdom_diff.h
browserView :: Info -> Class -> CG ()
browserView info modelC =
  case iView info of
    Nothing -> return ()
    Just vd ->
      do  rcMode <- gets gRc
          case (mdParams vd, paramOwns vd) of
            ([(_, c)], [own]) | c == modelC ->
              do  emit "/* DOM-b: the view of a browser program (runtime/fmn_vdom_diff.h); DOM-d: a document's view gives (title, body) */"
                  emit "static fmn_ref fmn_browser_view(void) {"
                  indented $
                    do  when (rcMode && own == Owned) (dupVars' modelC "fmn_app_model")
                        case mdResult vd of
                          CStruct [CRef, CRef] ->
                            do  emit (classType (mdResult vd) ++ " fmn_d = " ++ functionName vd ++ "(fmn_app_model);")
                                emit "fmn_browser_set_title(fmn_d.f0);"
                                emit "return fmn_d.f1;"
                          _ -> emit ("return " ++ functionName vd ++ "(fmn_app_model);")
                  emit "}"
                  let kind = case (iUrl info, mdResult vd) of { ((Just _, Just _), _) -> "2"; (_, CStruct _) -> "1"; _ -> "0" }
                  emit ("static FMN_UNUSED int fmn_browser_kind_of(void) { return " ++ kind ++ "; }     /* DOM-d: 0 sandbox or element, 1 document, 2 application */")
                  emit ""
            _ -> () <$ failWith "internal: the view of the browser program has an unexpected shape"


-- DOM-d: an application's onUrlChange (Elm's key()) and onUrlRequest sends, for runtime/fmn_vdom_diff.h's pointers
browserUrl :: Info -> Class -> CG ()
browserUrl info msgC =
  case iUrl info of
    (Just uc, Just ur)
      | [(_, uc0)] <- mdParams uc, [(_, hc)] <- mdParams ur, [hOwn] <- paramOwns ur, hc == CRef ->
          do  rcMode <- gets gRc
              let caps = Map.findWithDefault [] (mdClone uc) (iCaptured info) ++ Map.findWithDefault [] (mdClone ur) (iCaptured info)
              when (not (null caps)) (() <$ failWith "internal: the URL functions of the application capture variables")
              emit "/* DOM-d: an application's URL functions (runtime/fmn_vdom_diff.h) */"
              emit "static void fmn_browser_url_change(void) {"
              indented $
                do  emit (classType (mdResult uc) ++ " fmn_m = " ++ functionName uc ++ "((" ++ classType uc0 ++ ")0);")
                    m <- adaptOwn (mdResult uc) msgC "fmn_m"
                    emit ("fmn_app_step(" ++ m ++ ");")
              emit "}"
              emit "static void fmn_browser_url_request(fmn_ref fmn_href) {"
              indented $
                do  emit (classType (mdResult ur) ++ " fmn_m = " ++ functionName ur ++ "(fmn_href);")
                    when (rcMode && hOwn == Borrowed) (emit "fmn_drop(fmn_href);")
                    m <- adaptOwn (mdResult ur) msgC "fmn_m"
                    emit ("fmn_app_step(" ++ m ++ ");")
              emit "}"
              emit ""
    (Nothing, Nothing) -> return ()
    _ -> () <$ failWith "internal: the URL functions of the application have an unexpected shape"


-- the part of `fmn_main` from init to the end of the program's model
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
                (Just _, Just _) -> emit "fmn_browser_url_change_fn = fmn_browser_url_change; fmn_browser_url_request_fn = fmn_browser_url_request;   /* DOM-d: Elm's setup */"
                _ -> return ()
              emit (classType (mdResult initD) ++ " fmn_res = " ++ functionName initD ++ "(" ++ flagsArg ++ ");")
              m <- adaptOwn resModelC modelC "fmn_res.f0"
              emit ("fmn_app_model = " ++ m ++ ";")
              when (isJustV (iView info)) (emit "fmn_browser_start();                     /* DOM-b: the first draw (Elm's makeAnimator) */")
              if fx
                then
                  do  managerTable info
                      emit "fmn_app_send_fn = fmn_app_send;"
                      emit "fmn_platform_setup();                    /* E2: _Platform_setupEffects */"
                      emit "fmn_platform_enqueue(fmn_res.f1, fmn_app_subs());"
                else
                  do  when rcMode (mapM_ (\p -> emit ("fmn_drop(" ++ p ++ ");")) (refPaths cmdC "fmn_res.f1"))
                      emit "/* E2: the commands of init are dispatched */"
                      emit "fmn_app_subscriptions();"
              return True
        _ -> False <$ failWith "internal: the init of the program does not return a pair"


-- from the test steps to the end of the program's model (host: a program with ports or flags, E3a)
stepperRest :: Info -> MDef -> Bool -> CG ()
stepperRest info ud host =
  do  rcMode <- gets gRc
      let fx = not (null (iMgrs info))
      case mdParams ud of
        [(_, msgC), (_, modelC)] ->
          do  emit "#ifdef FMN_STEP_TEST"
              if msgC `elem` [CI64, CF64, CU32, CEnum, CUnit]
                then
                  do  emit "#ifndef FMN_STEP_TEST_MSG"
                      emit "#define FMN_STEP_TEST_MSG 0"
                      emit "#endif"
                      emit ("{ long fmn_i; for (fmn_i = 0; fmn_i < (long)(FMN_STEP_TEST); fmn_i++) fmn_app_step((" ++ classType msgC ++ ")(FMN_STEP_TEST_MSG)); }")
                else emit "#error \"FMN_STEP_TEST needs a message type of a scalar class\""
              emit "#endif"
              when (fx || isJustV (iView info)) (emit "fmn_sched_run();                         /* E2: the event loop, until no source is left */")
              emit "#ifdef FMN_STATS"
              emit "fmn_model_report();"
              emit "#endif"
              when fx (emit "fmn_platform_teardown();                 /* E2: the effect state, so a counted program ends with nothing live */")
              when (host && hasPorts info) (emit "fmn_ports_stop();                        /* E3a: the subscribers; later calls are FMN_E_STOPPED */")
              when (isJustV (iView info)) (emit "fmn_browser_stop();                      /* DOM-b: the node drawn last */")
              when rcMode (mapM_ (\p -> emit ("fmn_drop(" ++ p ++ ");")) (refPaths modelC "fmn_app_model"))
        _ -> () <$ failWith "internal: the update of the program does not take two arguments"


-- E3a, E3b (docs/E3-PORTS-DESIGN.md D11): the host's entry. The flags (consumed; NULL is none given, JavaScript's undefined) are decoded
-- by the port decoder of their type (refused: Elm's crash 2 text and FMN_E_DECODE, init does not run), moved into init, then the
-- model slot, the manager table and the first dispatch, as `_Platform_initialize`. () flags are never read (Elm: `succeed ()`).
appStart :: Info -> MDef -> MDef -> Maybe MType -> CG ()
appStart info initD ud flagsT =
  do  rcMode <- gets gRc
      emit "/* E3a, E3b: the host's entry (docs/E3-PORTS-DESIGN.md D11, runtime/fmn_ports_api.h) */"
      emit "int fmn_app_start(fmn_hv fmn_flags) {"
      indented $
        do  emit "if (fmn_app_started) { if (fmn_flags != NULL) fmn_hv_release(fmn_flags); return fmn_port_fail(FMN_E_INVALID, \"fmn_app_start: the program has started already%s\", NULL); }"
            emit "fmn_app_started = 1;"
            arg <-
              case flagsT of
                Nothing ->
                  do  emit "if (fmn_flags != NULL) fmn_hv_release(fmn_flags);      /* () flags: Elm's decoder is `succeed ()` */"
                      return Nothing
                Just t ->
                  do  let c = clsOf info t
                          pc = case mdParams initD of { [(_, k)] -> k; _ -> c }
                      dec <- helper (HPortDecW t)
                      emit "fmn_word fmn_fw;"
                      emit ("int fmn_rc = fmn_flags_take(fmn_flags, " ++ dec ++ ", " ++ PortDesc.cString (maybe "v" id (PortDesc.portDesc t)) ++ ", &fmn_fw);")
                      emit "if (fmn_rc != FMN_OK) return fmn_rc;"
                      v <- adaptOwn (abiClass c) pc ("fmn_fw" ++ wordSel c)
                      fv <- fresh "flags"
                      emit (classType pc ++ " " ++ fv ++ " = " ++ v ++ ";")
                      return (Just (fv, pc))
            ok <- stepperStart info initD ud (maybe "0" fst arg)
            -- the flags parameter of init when the inference borrows it: the decoded value is dropped here
            case (arg, paramOwns initD) of
              (Just (fv, pc), [Borrowed]) | ok && rcMode -> mapM_ (\p -> emit ("fmn_drop(" ++ p ++ ");")) (refPaths pc fv)
              _ -> return ()
            emit "return FMN_OK;"
      emit "}"
      emit ""


-- E3a: `fmn_main` of a program with ports or flags: the flags of FMN_FLAGS / FMN_FLAGS_FILE (none read for () flags), fmn_app_start
-- (a failure prints its text, Elm's crash 2 for flags, and ends with 1), the test runner; or a host's FMN_HOST_MAIN (tests)
hostMain :: Info -> MDef -> Maybe MType -> Bool -> CG ()
hostMain info ud flagsT runner =
  do  emit "#ifdef FMN_HOST_MAIN"
      emit "{ extern int FMN_HOST_MAIN(void); int fmn_hrc = FMN_HOST_MAIN(); if (fmn_hrc != 0) return fmn_hrc; }    /* a host program (tests): it calls fmn_app_start */"
      emit "#else"
      emit ("if (fmn_app_start(" ++ (if flagsT == Nothing then "NULL" else if runner then "fmn_runner_flags()" else "fmn_flags_env()") ++ ") != FMN_OK) { fflush(stdout); fprintf(stderr, \"%s\\n\", fmn_port_error()); return 1; }")
      when (hasPorts info) (emit "fmn_runner_start();                      /* E3a: the test runner: a printer on each outgoing port, then FMN_PORTS_IN */")
      when (runner && "exit" `elem` outPorts info) (emit "fmn_runner_exit_port();                  /* IO-b: `port exit` ends the program (fmn_runner.h) */")
      when (runner && Stdin.runnerInputUsed (inPorts info)) (emit "fmn_runner_input();                      /* IO-c: stdin lines on `port input` (fmn_runner.h) */")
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


-- E2: the manager table (runtime/fmn_sched.h `fmn_mgr_def`), in Elm's order (Firmiana.Mono.ManagerTable): init (a task, one count for the
-- table), onEffects, onSelfMsg and the map functions as closures (static: top level clones capture nothing)
managerTable :: Info -> CG ()
managerTable info =
  do  -- E2 step 7: for the Sub.map nodes over an incoming port, whether the inner message of each Sub.map pair is a reference
      when (not (null [ () | SPort False _ _ <- iMgrs info ])) $
        do  emit ("static const unsigned char fmn_subpair_tab[] = { " ++ List.intercalate ", " ("0" : [ if abiClass a == CRef then "1" else "0" | (a, _) <- mpSub (iPairs info) ]) ++ " };")
            emit "fmn_subpair_ref = fmn_subpair_tab;"
      forM_ (zip [0 :: Int ..] (iMgrs info)) $ \(i, sl) ->
        case sl of
          SElm me -> elmManager i me
          SPort True name _ -> emit ("fmn_port_out_def(" ++ PortDesc.cString name ++ ");")
          SPort False name t ->
            do  dec <- helper (HPortDecW t)
                -- E3a: the description of the payload type, for Elm's error text of a refused value (runtime/fmn_ports.h fmn_pd_explain)
                emit ("fmn_port_in_def(" ++ PortDesc.cString name ++ ", " ++ dec ++ ", " ++ (if abiClass (clsOf info t) == CRef then "1" else "0") ++ ", "
                      ++ PortDesc.cString (maybe "v" id (PortDesc.portDesc t)) ++ ");")
  where
    elmManager i me =
      do  let n = show i
              clo d = closureValue info d
              arr nm ds pairs =
                if null ds || null pairs then return "NULL" else
                  do  vs <- mapM (\pr -> maybe (return "(fmn_ref)0") clo (mapCloneAt ds pr)) pairs
                      emit ("static const fmn_ref " ++ nm ++ "[] = { " ++ List.intercalate ", " vs ++ " };")
                      return nm
          initV <- genExpr info (MExpr CRef (MGlobal (mdClone (meInit me))))
          emit ("fmn_ref fmn_mi" ++ n ++ " = " ++ initV ++ ";")
          emit ("FMN_RC_DUP(fmn_mi" ++ n ++ ");")
          eff <- clo (meOnEffects me)
          slf <- clo (meOnSelf me)
          cm <- arr ("fmn_mcm" ++ n) (meCmdMaps me) (mpCmd (iPairs info))
          sm <- arr ("fmn_msm" ++ n) (meSubMaps me) (mpSub (iPairs info))
          let stateRef = case mdParams (meOnEffects me) of { [] -> False; ps -> abiClass (snd (last ps)) == CRef }
              b x = if x then "1" else "0"
          emit ("fmn_mgr_def(" ++ PortDesc.cString (meHome me) ++ ", fmn_mi" ++ n ++ ", " ++ eff ++ ", " ++ slf ++ ", " ++ cm ++ ", " ++ sm ++ ", "
                ++ b (meHasCmd me) ++ ", " ++ b (meHasSub me) ++ ", " ++ b stateRef ++ ");")
