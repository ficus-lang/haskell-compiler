module WasmYieldMt
  ( drain
  , drain'
  )
  where

-- T1c-4: WasmYield's drain in an MT program (a native .gui that reaches Concurrent.spawn; Ficus.Mono.MtSched's text of
-- fic_sched_enqueue). The budget, the deferred actions and the settling belong to the program thread (fic_mt_self 0), the only one that
-- the host calls; a worker runs its own queue as in every MT program (fic_mt_more, its budget), and shares no state of WASM-yield.


-- | the text of Ficus.Mono.MtSched after the header of fic_sched_enqueue
drain :: String
drain =
  "  if (p != NULL) fic_rq_push(p);                                   /* T1c-3: NULL runs the queue (a worker's turn) */\n"
  ++ "  if (fic_sched_working) return;\n  fic_sched_working = 1;\n  while (fic_rq_len != 0 && fic_mt_more()"


drain' :: String
drain' =
  "  if (p != NULL) { if (!fic_sched_working && fic_mt_self == 0) fic_wasm_yield_settle(); fic_rq_push(p); }   /* WASM-yield, T1c-4: the\n"
  ++ "                                       program thread only; NULL drains only (a worker's turn too) */\n"
  ++ "  if (fic_sched_working) return;\n  fic_sched_working = 1;\n"
  ++ "  while ((fic_rq_len != 0 || (fic_mt_self == 0 && fic_wasm_yield_next())) && fic_mt_more() && (fic_mt_self != 0 || fic_wasm_yield_go())"
