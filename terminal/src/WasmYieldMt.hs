module WasmYieldMt
  ( drain
  , drain'
  )
  where

-- T1c-4: WasmYield's drain in an MT program (a native .gui that reaches Concurrent.spawn; Firmiana.Mono.MtSched's text of
-- fmn_sched_enqueue). The budget, the deferred actions and the settling belong to the program thread (fmn_mt_self 0), the only one that
-- the host calls; a worker runs its own queue as in every MT program (fmn_mt_more, its budget), and shares no state of WASM-yield.


-- | the text of Firmiana.Mono.MtSched after the header of fmn_sched_enqueue
drain :: String
drain =
  "  if (p != NULL) fmn_rq_push(p);                                   /* T1c-3: NULL runs the queue (a worker's turn) */\n"
  ++ "  if (fmn_sched_working) return;\n  fmn_sched_working = 1;\n  while (fmn_rq_len != 0 && fmn_mt_more()"


drain' :: String
drain' =
  "  if (p != NULL) { if (!fmn_sched_working && fmn_mt_self == 0) fmn_wasm_yield_settle(); fmn_rq_push(p); }   /* WASM-yield, T1c-4: the\n"
  ++ "                                       program thread only; NULL drains only (a worker's turn too) */\n"
  ++ "  if (fmn_sched_working) return;\n  fmn_sched_working = 1;\n"
  ++ "  while ((fmn_rq_len != 0 || (fmn_mt_self == 0 && fmn_wasm_yield_next())) && fmn_mt_more() && (fmn_mt_self != 0 || fmn_wasm_yield_go())"
