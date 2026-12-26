module WasmYield
  ( patchProgram
  )
  where

-- WASM-yield (runtime/fmn_wasm_yield.h): the reactor's drain stops on a budget. The program's C of a reactor build gets two lines of
-- fmn_sched_enqueue changed (the only place that steps processes). Native order within one call: once a drain has stopped on the
-- budget, what comes next from outside a drain must not run ahead of the queued work. The runtime's two loops of such actions,
-- the managers' spawns (fmn_platform_setup) and their effect mails (fmn_platform_dispatch), defer each action (fmn_wasm_yield_defer:
-- the drain takes it when its queue is empty, where the native drain would have returned), and the batch loop of
-- fmn_platform_enqueue suspends with its batches (fmn_fx_active kept, as natively during the deferred mails) and is resumed by the
-- drain one batch at a time; any other enqueue from outside, and
-- the stepper fmn_app_step (update, then the effects: a port, a DOM event, a URL change), settle the queued work first
-- (fmn_wasm_yield_settle). Native and WASI command builds keep the text as it is.

import qualified Data.List as List
import Data.List.Utils (breakOn)

import qualified WasmYieldMt


-- | the program's C for a reactor: Right unchanged when it has no scheduler, Left when an anchor is not found exactly once
patchProgram :: String -> Either String String
patchProgram text
  | not (header `List.isInfixOf` text) = Right text
  | otherwise =
      do  t1 <- replaceOnce "the drain of fmn_sched_enqueue" (header ++ old) (protos ++ header ++ new) text
          t2 <- replaceOnce "the spawn of fmn_platform_setup" setup setup' t1
          t3 <- replaceOnce "the mail of fmn_platform_dispatch" dispatch dispatch' t2
          t4 <- replaceOnce "the batch loop of fmn_platform_enqueue" fxLoop fxLoop' t3
          t5 <- replaceOnce "the end of fmn_platform_enqueue's batch loop" fxEnd fxEnd' t4
          patchStep t5
  where
    header = "static void fmn_sched_enqueue(fmn_ref p) {\n"
    (old, new) = if (header ++ WasmYieldMt.drain) `List.isInfixOf` text then (WasmYieldMt.drain, WasmYieldMt.drain') else (drain, drain')     -- T1c-4
    protos =
      "static int fmn_wasm_yield_go(void);     /* WASM-yield: the drain stops on the call's budget (runtime/fmn_wasm_yield.h) */\n"
      ++ "static int fmn_wasm_yield_next(void);\nstatic void fmn_wasm_yield_settle(void);\n"
      ++ "static void fmn_wasm_yield_defer(fmn_ref proc, fmn_ref mail);\nstatic int fmn_wasm_yield_fx_wait(void);\n"
    drain = "  fmn_rq_push(p);\n  if (fmn_sched_working) return;\n  fmn_sched_working = 1;\n  while (fmn_rq_len != 0"
    drain' =
      "  if (p != NULL) { if (!fmn_sched_working) fmn_wasm_yield_settle(); fmn_rq_push(p); }   /* WASM-yield: NULL drains only; from\n"
      ++ "                                       outside a drain, work a budget stop left queued runs first (native order) */\n"
      ++ "  if (fmn_sched_working) return;\n  fmn_sched_working = 1;\n"
      ++ "  while ((fmn_rq_len != 0 || fmn_wasm_yield_next()) && fmn_wasm_yield_go()"      -- the queue, else the next deferred action, within the budget
    setup = "    FMN_RC_DUP(proc);\n    fmn_sched_enqueue(proc);\n"
    setup' = "    FMN_RC_DUP(proc);\n    fmn_wasm_yield_defer(proc, NULL);              /* WASM-yield: after queued work */\n"
    dispatch = "    fmn_sched_raw_send(((fmn_router *)g->router)->proc, fmn_mail_new(FMN_MAIL_FX, fmn_w_p(cmds), fmn_w_p(subs), 2));\n"
    fxLoop = "  fmn_fx_active = 1;\n  while (fmn_fxq_len != 0) {\n"
    fxLoop' = fxLoop ++ "    if (fmn_wasm_yield_fx_wait()) return;          /* WASM-yield: the batch waits; the drain resumes the loop */\n"
    fxEnd = "    FMN_RC_DROP(c); FMN_RC_DROP(s);\n  }\n  fmn_fx_active = 0;\n"
    fxEnd' = "    FMN_RC_DROP(c); FMN_RC_DROP(s);\n  }\n"
      ++ "  if (fmn_wasm_yield_fx_wait()) return;            /* WASM-yield: a drain of the loop stopped: active until it ends */\n"
      ++ "  fmn_fx_active = 0;\n"
    dispatch' = "    fmn_wasm_yield_defer(((fmn_router *)g->router)->proc, fmn_mail_new(FMN_MAIL_FX, fmn_w_p(cmds), fmn_w_p(subs), 2));   /* WASM-yield */\n"


replaceOnce :: String -> String -> String -> String -> Either String String
replaceOnce what old new t =
  case breakOn old t of
    Just (a, b) | breakOn old b == Nothing -> Right (a ++ new ++ b)
    _ -> Left ("internal: WASM-yield: the program's C has not exactly one " ++ what)


-- | the stepper (after the scheduler's text): `fmn_wasm_yield_settle();` first in its body; a program without one is unchanged
patchStep :: String -> Either String String
patchStep text =
  case breakOn stepHead text of
    Nothing -> Right text
    Just (a, b) ->
      case (breakOn stepHead b, break (== '{') b) of
        (Nothing, (sig, '{' : '\n' : body)) ->
          Right (a ++ stepHead ++ sig ++ "{\n  fmn_wasm_yield_settle();                 /* WASM-yield: queued work first */\n" ++ body)
        (Just _, _) -> Left "internal: WASM-yield: more than one fmn_app_step"
        _ -> Left "internal: WASM-yield: fmn_app_step has an unexpected shape"
  where
    stepHead = "static FMN_UNUSED void fmn_app_step("
