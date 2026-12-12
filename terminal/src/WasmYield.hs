module WasmYield
  ( patchProgram
  )
  where

-- WASM-yield (runtime/fic_wasm_yield.h): the reactor's drain stops on a budget. The program's C of a reactor build gets two lines of
-- fic_sched_enqueue changed (the only place that steps processes). Native order within one call: once a drain has stopped on the
-- budget, what comes next from outside a drain must not run ahead of the queued work. The runtime's two loops of such actions,
-- the managers' spawns (fic_platform_setup) and their effect mails (fic_platform_dispatch), defer each action (fic_wasm_yield_defer:
-- the drain takes it when its queue is empty, where the native drain would have returned), and the batch loop of
-- fic_platform_enqueue suspends with its batches (fic_fx_active kept, as natively during the deferred mails) and is resumed by the
-- drain one batch at a time; any other enqueue from outside, and
-- the stepper fic_app_step (update, then the effects: a port, a DOM event, a URL change), settle the queued work first
-- (fic_wasm_yield_settle). Native and WASI command builds keep the text as it is.

import qualified Data.List as List

import qualified WasmYieldMt


-- | the program's C for a reactor: Right unchanged when it has no scheduler, Left when an anchor is not found exactly once
patchProgram :: String -> Either String String
patchProgram text
  | not (header `List.isInfixOf` text) = Right text
  | otherwise =
      do  t1 <- replaceOnce "the drain of fic_sched_enqueue" (header ++ old) (protos ++ header ++ new) text
          t2 <- replaceOnce "the spawn of fic_platform_setup" setup setup' t1
          t3 <- replaceOnce "the mail of fic_platform_dispatch" dispatch dispatch' t2
          t4 <- replaceOnce "the batch loop of fic_platform_enqueue" fxLoop fxLoop' t3
          t5 <- replaceOnce "the end of fic_platform_enqueue's batch loop" fxEnd fxEnd' t4
          patchStep t5
  where
    header = "static void fic_sched_enqueue(fic_ref p) {\n"
    (old, new) = if (header ++ WasmYieldMt.drain) `List.isInfixOf` text then (WasmYieldMt.drain, WasmYieldMt.drain') else (drain, drain')     -- T1c-4
    protos =
      "static int fic_wasm_yield_go(void);     /* WASM-yield: the drain stops on the call's budget (runtime/fic_wasm_yield.h) */\n"
      ++ "static int fic_wasm_yield_next(void);\nstatic void fic_wasm_yield_settle(void);\n"
      ++ "static void fic_wasm_yield_defer(fic_ref proc, fic_ref mail);\nstatic int fic_wasm_yield_fx_wait(void);\n"
    drain = "  fic_rq_push(p);\n  if (fic_sched_working) return;\n  fic_sched_working = 1;\n  while (fic_rq_len != 0"
    drain' =
      "  if (p != NULL) { if (!fic_sched_working) fic_wasm_yield_settle(); fic_rq_push(p); }   /* WASM-yield: NULL drains only; from\n"
      ++ "                                       outside a drain, work a budget stop left queued runs first (native order) */\n"
      ++ "  if (fic_sched_working) return;\n  fic_sched_working = 1;\n"
      ++ "  while ((fic_rq_len != 0 || fic_wasm_yield_next()) && fic_wasm_yield_go()"      -- the queue, else the next deferred action, within the budget
    setup = "    FIC_RC_DUP(proc);\n    fic_sched_enqueue(proc);\n"
    setup' = "    FIC_RC_DUP(proc);\n    fic_wasm_yield_defer(proc, NULL);              /* WASM-yield: after queued work */\n"
    dispatch = "    fic_sched_raw_send(((fic_router *)g->router)->proc, fic_mail_new(FIC_MAIL_FX, fic_w_p(cmds), fic_w_p(subs), 2));\n"
    fxLoop = "  fic_fx_active = 1;\n  while (fic_fxq_len != 0) {\n"
    fxLoop' = fxLoop ++ "    if (fic_wasm_yield_fx_wait()) return;          /* WASM-yield: the batch waits; the drain resumes the loop */\n"
    fxEnd = "    FIC_RC_DROP(c); FIC_RC_DROP(s);\n  }\n  fic_fx_active = 0;\n"
    fxEnd' = "    FIC_RC_DROP(c); FIC_RC_DROP(s);\n  }\n"
      ++ "  if (fic_wasm_yield_fx_wait()) return;            /* WASM-yield: a drain of the loop stopped: active until it ends */\n"
      ++ "  fic_fx_active = 0;\n"
    dispatch' = "    fic_wasm_yield_defer(((fic_router *)g->router)->proc, fic_mail_new(FIC_MAIL_FX, fic_w_p(cmds), fic_w_p(subs), 2));   /* WASM-yield */\n"


replaceOnce :: String -> String -> String -> String -> Either String String
replaceOnce what old new t =
  case breakOn old t of
    Just (a, b) | breakOn old b == Nothing -> Right (a ++ new ++ b)
    _ -> Left ("internal: WASM-yield: the program's C has not exactly one " ++ what)


-- | the stepper (after the scheduler's text): `fic_wasm_yield_settle();` first in its body; a program without one is unchanged
patchStep :: String -> Either String String
patchStep text =
  case breakOn stepHead text of
    Nothing -> Right text
    Just (a, b) ->
      case (breakOn stepHead b, break (== '{') b) of
        (Nothing, (sig, '{' : '\n' : body)) ->
          Right (a ++ stepHead ++ sig ++ "{\n  fic_wasm_yield_settle();                 /* WASM-yield: queued work first */\n" ++ body)
        (Just _, _) -> Left "internal: WASM-yield: more than one fic_app_step"
        _ -> Left "internal: WASM-yield: fic_app_step has an unexpected shape"
  where
    stepHead = "static FIC_UNUSED void fic_app_step("


breakOn :: String -> String -> Maybe (String, String)
breakOn pat = go ""
  where
    go acc r
      | pat `List.isPrefixOf` r = Just (reverse acc, drop (length pat) r)
      | otherwise = case r of { [] -> Nothing; c : r' -> go (c : acc) r' }
