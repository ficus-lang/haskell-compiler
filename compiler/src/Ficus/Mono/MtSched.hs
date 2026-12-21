{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.MtSched
  ( patchSched
  )
  where


-- T1c-2: the hooks of an MT program in runtime/fic_sched.h, after every other patch (Concurrent's step loop, IO-c's timer loop).
-- They tell the owner check of FIC_CHECK builds (runtime/fic_mt_owner.h) which domain runs: a process's step runs in the domain of the
-- process, a timer's work (a sleep's resume, the task of an interval) in the domain of the process that set it. In every other build
-- the macros are empty. ST programs, and MT programs without Concurrent's scheduler, keep the text unchanged.
--
-- T1c-3 (runtime/fic_mt_work.h): the workers.
--   - TLS: the run queue, the timer heap, fic_sched_working and the process being stepped (Concurrent's fic_conc_cur_p) are thread
--     local, so each worker runs this stepping code on its own queue; an E2 process's id is unique over the threads and says its
--     thread (guid * FIC_MT_HOMES + thread);
--   - fic_sched_enqueue(NULL) runs the queue without adding to it (a worker's turn), for at most fic_mt_left steps (the budget);
--   - fic_sched_bind_async starts with fic_mt_bind_hook (a binding a worker cannot run is posted to the loop thread; the kill of a
--     process waiting on one cancels it), E2's kill with fic_mt_ekill_hook (a process of another thread is killed by that thread;
--     MT-F1b: one of this thread gives up what it holds in its own domain);
--   - a process has a field `posted` (atomic): the claim on its posted binding, taken by the loop thread's start or by the kill
--     (T1c-4, fic_mt_call.h);
--   - the end of a step with an empty stack is the end of the process (fic_mt_proc_done: a proxy's result, root and mailbox given up);
--   - the loop's run (IO-c's patch; an MT program always has runtime/fic_loop.h) ends only when the workers are idle too, after a last
--     drain of the posts; the teardown starts by stopping and joining the workers.


import qualified Ficus.TextScan as TextScan


patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "    fic_conc_cur_p = q;\n    fic_sched_step((fic_proc *)q);\n    fic_conc_cur_p = NULL;\n    FIC_RC_DROP(q);\n"
              "    fic_conc_cur_p = q;\n    FIC_MT_DOM_PUSH_OF(q);                                      /* T1c-2: the domain of the process (fic_mt_owner.h) */\n    fic_sched_step((fic_proc *)q);\n    fic_conc_cur_p = NULL;\n    FIC_RC_DROP(q);\n    FIC_MT_DOM_POP();\n"
              text
      t2 <- replaceOnce
              "    t = fic_tm_pop_at(0);\n"
              "    t = fic_tm_pop_at(0);\n    FIC_MT_DOM_PUSH_OF(t.proc);                                 /* T1c-2: the domain of the timer's process */\n"
              t1
      t3 <- replaceOnce
              "      FIC_RC_DROP(t.proc);\n    } else {"
              "      FIC_RC_DROP(t.proc);\n      FIC_MT_DOM_POP();\n    } else {"
              t2
      t4 <- replaceOnce
              "      { fic_ref q = fic_sched_raw_spawn(task); FIC_RC_DROP(q); }\n"
              "      { fic_ref q = fic_sched_raw_spawn(task); FIC_RC_DROP(q); }\n      FIC_MT_DOM_POP();\n"
              t3
      -- T1c-3
      t5 <- replaceOnce
              "static int fic_sched_working;\nstatic fic_ref *fic_rq; static size_t fic_rq_head, fic_rq_len, fic_rq_cap;\n"
              "static FIC_TLS int fic_sched_working;                             /* T1c-3: per thread (Ficus.Mono.MtSched) */\nstatic FIC_TLS fic_ref *fic_rq; static FIC_TLS size_t fic_rq_head, fic_rq_len, fic_rq_cap;\n"
              t4
      t6 <- replaceOnce
              "static fic_timer *fic_tm; static size_t fic_tm_len, fic_tm_cap;\nstatic uint64_t fic_tm_seq;\n"
              "static FIC_TLS fic_timer *fic_tm; static FIC_TLS size_t fic_tm_len, fic_tm_cap;   /* T1c-3: per thread */\nstatic FIC_TLS uint64_t fic_tm_seq;\n"
              t5
      t7 <- replaceOnce
              "static void *fic_conc_cur_p;\n"
              "static FIC_TLS void *fic_conc_cur_p;                              /* T1c-3: per thread */\n"
              t6
      t8 <- replaceOnce
              "  p->id = fic_sched_guid++;"
              "  p->id = (int64_t)__atomic_fetch_add(&fic_sched_guid, 1, __ATOMIC_RELAXED) * FIC_MT_HOMES + (int64_t)fic_mt_self;   /* T1c-3: unique, says its thread */\n "
              t7
      t9 <- replaceOnce
              "static void fic_sched_enqueue(fic_ref p) {\n  fic_rq_push(p);\n"
              "static void fic_sched_enqueue(fic_ref p) {\n  if (p != NULL) fic_rq_push(p);                                   /* T1c-3: NULL runs the queue (a worker's turn) */\n"
              t8
      t10 <- replaceOnce
              "  fic_sched_working = 1;\n  while (fic_rq_len != 0"
              "  fic_sched_working = 1;\n  while (fic_rq_len != 0 && fic_mt_more()"
              t9
      t11 <- replaceOnce
              "static void fic_sched_bind_async(fic_proc *p, fic_task_bind *b) {\n"
              "static void fic_sched_bind_async(fic_proc *p, fic_task_bind *b) {\n  if (fic_mt_bind_hook(p, b)) return;                              /* T1c-3: posted bindings (fic_mt_work.h) */\n"
              t10
      t12 <- replaceOnce
              "  case FIC_BIND_KILL: {\n    fic_proc *q = (fic_proc *)b->a.p;\n"
              "  case FIC_BIND_KILL: {\n    fic_proc *q = (fic_proc *)b->a.p;\n    if (fic_mt_ekill_hook(p, q)) break;                            /* T1c-3: a process of another thread */\n    FIC_MT_DOM_PUSH_OF(b->a.p);                                   /* MT-F1b: what q holds is dropped in the domain of q */\n"
              t11
      t13 <- replaceOnce
              "      if (p->stack == FIC_NONE) return;                            /* done: a failure of a spawned task is silent */\n"
              "      if (p->stack == FIC_NONE) { fic_mt_proc_done(p, r); return; }   /* done (T1c-3: a proxy's result; M1: root and mailbox given up here) */\n"
              t12
      t14 <- replaceOnce
              "    if (!fic_loop_busy()) break;\n"
              "    if (!fic_loop_busy() && !fic_mt_busy()) { if (fic_loop_drain()) continue; break; }   /* T1c-3: the workers are idle too */\n"
              t13
      t15 <- replaceOnce
              "static FIC_UNUSED void fic_platform_teardown(void) {\n  int i;\n"
              "static FIC_UNUSED void fic_platform_teardown(void) {\n  int i;\n  fic_mt_workers_stop();                                            /* T1c-3: stopped and joined first (fic_mt_work.h) */\n"
              t14
      -- T1c-4
      t16 <- replaceOnce
              "uint32_t seq; int32_t timer; } fic_proc;\n"
              "uint32_t seq; int32_t timer; int32_t posted; } fic_proc;   /* T1c-4: posted, atomic (fic_mt_call.h) */\n"
              t15
      -- MT-F1b
      t17 <- replaceOnce
              "      FIC_RC_DROP(mbox);\n    }\n    fic_sched_resume(p, "
              "      FIC_RC_DROP(mbox);\n    }\n    FIC_MT_DOM_POP();                                             /* MT-F1b */\n    fic_sched_resume(p, "
              t16
      return (header ++ t17)
  where
    header =
      unlines
        [ "/* T1c-3: fic_sched.h with the workers' hooks (Ficus.Mono.MtSched; runtime/fic_mt_work.h) */"
        , "#define FIC_MT_HOMES 256                                           /* an E2 id is guid * FIC_MT_HOMES + its thread */"
        , "static FIC_TLS uint32_t fic_mt_self;                               /* this thread: 0 the loop thread, 1.. a worker */"
        , "static FIC_TLS size_t fic_mt_left = (size_t)-1;                    /* the steps left in this turn (a worker's budget) */"
        , "static int fic_mt_stop_flag;                                       /* atomic: the workers stop (fic_mt_stop.h) */"
        , "static int fic_mt_more(void) {                                     /* a worker also stops its turn when the program ends (T1c-3 M2) */"
        , "  if (fic_mt_left == 0 || (fic_mt_self != 0 && __atomic_load_n(&fic_mt_stop_flag, __ATOMIC_ACQUIRE))) return 0;"
        , "  fic_mt_left--;"
        , "  return 1;"
        , "}"
        , "static size_t fic_mt_nproxy;                                       /* the posted bindings running (loop thread) */"
        , "static int fic_mt_bind_hook(void *p, void *b);"
        , "static int fic_mt_ekill_hook(void *p, void *q);"
        , "static void fic_mt_proc_done(void *p, void *r);"
        , "static int fic_mt_busy(void);"
        , "static void fic_mt_workers_stop(void);"
        ]


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn text of
    Just (a, b) | Nothing <- breakOn b -> Right (a ++ new ++ b)
    _ -> Left ("internal: MtSched.patchSched: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') (dropWhile (== ' ') old) ++ "`")
  where
    breakOn =
      TextScan.breakOnce old     -- T5-E1: on the String kernels in the port
