/* fic_wasm_yield.h -- WASM-yield: the reactor's drain stops on a budget, so a page stays responsive during long work (appended to the
 * reactor unit after fic_wasm_host.h by WasmReactor; native C is unchanged).
 *
 * The drain of fic_sched_enqueue is the only place that steps processes (Ficus.Mono.Concurrent F5). For a reactor build,
 * WasmYield.patchProgram changes it in the program's C: the loop runs while there is a process (else the next deferred action,
 * fic_wasm_yield_next) and `fic_wasm_yield_go()` allows another step; `fic_sched_enqueue(NULL)` drains without queueing anything.
 * Native order inside one call: after a stop, what comes next from outside a drain must not run ahead of the queued work. The
 * managers' spawns and effect mails are deferred actions (fic_wasm_yield_defer), fic_platform_enqueue's batch loop stays active
 * (fic_wasm_yield_fx_wait), and any other enqueue from outside, or an update (fic_app_step), settles the work first.
 *
 * The budget is per export call (outermost: fic_wasm_depth 0). It is spent by steps: a step runs one process until it waits, so its
 * length is the program's. Real clock: the slice ends when FIC_WASM_SLICE_MS ms have passed since the call's first step, read every
 * FIC_WASM_CHECK steps (the clock is a host import). Virtual clock (FIC_TIME): the slice is FIC_WASM_VSTEPS steps, so the stopping
 * points are deterministic. A slice always runs at least one step. Tests: FIC_WASM_YIELD_STEPS=N (env) forces N steps per slice on
 * either clock; FIC_WASM_YIELD_MS=X sets the slice; X = 0 turns yielding off.
 *
 * When the budget runs out with work queued, the queue is left as it is (Elm's FIFO order) and the export returns -3 (fic_wasm_next);
 * the shim calls fic_wasm_continue from a later macrotask (a MessageChannel post; setImmediate under node), with a new budget.
 * Elm's order of outside events: while work is queued the shim holds every event that would call in (a port send, a DOM event's
 * message, a timer tick, a host answer, ...) and runs them in order once the work has ended, as after Elm's synchronous drain.
 * fic_wasm_yield_finish (the queued work to the end at once) is the fallback for an entry that is not held, and for the test
 * export fic_wasm_finish; fic_wasm_yield_drop is for app.stop().
 * Work queued at a stop that was not the budget's (IO-a's Cli.exit) is not continued: -3 needs fic_wy_stopped or deferred work.
 */
#ifdef FIC_SCHED_H
#include <time.h>

#ifndef FIC_WASM_SLICE_MS
#  define FIC_WASM_SLICE_MS 8.0       /* half a 60 Hz frame */
#endif
#ifndef FIC_WASM_CHECK
#  define FIC_WASM_CHECK 16           /* steps between clock reads */
#endif
#ifndef FIC_WASM_VSTEPS
#  define FIC_WASM_VSTEPS 4096        /* steps per slice under FIC_TIME */
#endif

static int fic_wy_ready;              /* the settings were read */
static long fic_wy_max;               /* > 0: a step budget */
static double fic_wy_slice;           /* else: the slice in ms (<= 0: no yielding) */
static long fic_wy_steps;             /* steps of this call */
static double fic_wy_start;           /* the clock at the call's first step */
static int fic_wy_spent;              /* the budget of this call has run out */
static int fic_wy_stopped;            /* a drain stopped on the budget with work queued */
static int fic_wy_unlimited;          /* fic_wasm_yield_finish runs */
/* the deferred actions (fic_wasm_yield_defer), in order: a mail for a process (proc counted), or a process to queue (mail NULL) */
typedef struct { fic_ref proc, mail; } fic_wy_act;
static fic_wy_act *fic_wy_acts; static size_t fic_wy_a0, fic_wy_na, fic_wy_capa;
static int fic_wy_fx_held;            /* fic_platform_enqueue's batch loop is suspended (fic_fx_active stays 1) */
static int fic_wy_in_fx;              /* the drain dispatches a resumed batch: its mails are deferred, one at a time */

/* work is waiting for later: the queue a budget stop left, deferred actions, or suspended effect batches */
static int fic_wy_waiting(void) { return (fic_wy_stopped && fic_rq_len != 0) || fic_wy_a0 != fic_wy_na || (fic_wy_fx_held && fic_fxq_len != 0); }

/* the first statement of fic_platform_enqueue's batch loop, and the test after it (WasmYield): while work waits (or while the drain
   resumes the loop), the loop is left with fic_fx_active set, as natively while its drains (and the deferred mails) still run: the
   updates of those drains queue their batches, and the drain takes them when its queue is empty */
static int fic_wasm_yield_fx_wait(void) {
  if (fic_wy_in_fx || (!fic_sched_working && fic_wy_waiting())) { fic_wy_fx_held = 1; return 1; }
  return 0;
}

/* the runtime's multi-action loops (fic_platform_setup: proc to queue, mail NULL; fic_platform_dispatch: the effects mail): from
   outside a drain, while work waits, the action waits behind it (the drain takes it where the native drain would have returned) */
static void fic_wasm_yield_defer(fic_ref proc, fic_ref mail) {
  if (fic_wy_in_fx || (!fic_sched_working && fic_wy_waiting())) {
    if (fic_wy_na == fic_wy_capa) {
      size_t cap = fic_wy_capa == 0 ? 16 : fic_wy_capa * 2;
      fic_wy_act *a = (fic_wy_act *)realloc(fic_wy_acts, cap * sizeof(fic_wy_act));
      if (a == NULL) abort();
      fic_wy_acts = a; fic_wy_capa = cap;
    }
    if (mail != NULL) FIC_RC_DUP(proc);
    fic_wy_acts[fic_wy_na].proc = proc; fic_wy_acts[fic_wy_na].mail = mail; fic_wy_na++;
    return;
  }
  if (mail != NULL) fic_sched_raw_send(proc, mail); else fic_sched_enqueue(proc);
}

/* R2 #1 (WasmYieldO9): an FX mail for proc waits among the deferred actions, so its manager's dispatch is under way (Concurrent's O9) */
static FIC_UNUSED int fic_wasm_yield_fx_to(fic_ref proc) {
  size_t i;
  for (i = fic_wy_a0; i < fic_wy_na; i++)
    if (fic_wy_acts[i].proc == proc && fic_wy_acts[i].mail != NULL && ((fic_mail *)fic_wy_acts[i].mail)->kind == FIC_MAIL_FX) return 1;
  return 0;
}

/* the patched drain's first condition: a process is queued, else the next deferred action is taken (inside the drain it only
   queues) until one queues something */
static int fic_wasm_yield_next(void) {
  while (fic_rq_len == 0) {
    if (fic_wy_a0 != fic_wy_na) {
      fic_wy_act a = fic_wy_acts[fic_wy_a0++];
      if (fic_wy_a0 == fic_wy_na) fic_wy_a0 = fic_wy_na = 0;
      if (a.mail != NULL) { fic_sched_raw_send(a.proc, a.mail); FIC_RC_DROP(a.proc); }
      else fic_sched_enqueue(a.proc);
    } else if (fic_wy_fx_held && fic_fxq_len != 0) {               /* the next batch: fic_platform_enqueue's loop body */
      fic_ref c = fic_fxq[fic_fxq_head], s = fic_fxq[fic_fxq_head + 1];
      fic_fxq_head += 2; fic_fxq_len -= 2;
      if (fic_fxq_len == 0) fic_fxq_head = 0;
      fic_wy_in_fx = 1;
      fic_platform_dispatch(c, s);
      fic_wy_in_fx = 0;
      FIC_RC_DROP(c); FIC_RC_DROP(s);
    } else {
      if (fic_wy_fx_held) { fic_wy_fx_held = 0; fic_fx_active = 0; }  /* the loop's end */
      break;
    }
  }
  return fic_rq_len != 0;
}

static double fic_wy_clock(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec * 1e3 + (double)ts.tv_nsec / 1e6;
}

static void fic_wy_config(void) {
  const char *s = getenv("FIC_WASM_YIELD_STEPS");
  fic_clock_init();
  fic_wy_ready = 1;
  fic_wy_slice = FIC_WASM_SLICE_MS;
  if (s != NULL && *s != 0) fic_wy_max = strtol(s, NULL, 10);
  else if (fic_clock_virtual == 1) fic_wy_max = FIC_WASM_VSTEPS;
  s = getenv("FIC_WASM_YIELD_MS");
  if (s != NULL && *s != 0) { fic_wy_slice = strtod(s, NULL); if (fic_wy_slice <= 0) fic_wy_max = 0; }
}

/* the patched drain's condition: may another step run in this call? */
static int fic_wasm_yield_go(void) {
  if (fic_wy_unlimited) return 1;
  if (fic_wy_spent) { fic_wy_stopped = 1; return 0; }
  if (!fic_wy_ready) fic_wy_config();
  if (fic_wy_max > 0) {
    if (fic_wy_steps < fic_wy_max) { fic_wy_steps++; return 1; }
  } else {
    if (fic_wy_slice <= 0) return 1;
    if (fic_wy_steps == 0) fic_wy_start = fic_wy_clock();
    else if (fic_wy_steps % FIC_WASM_CHECK == 0 && fic_wy_clock() - fic_wy_start >= fic_wy_slice) goto spent;
    fic_wy_steps++;
    return 1;
  }
spent:
  fic_wy_spent = 1;
  fic_wy_stopped = 1;
  return 0;
}

/* the patched fic_sched_enqueue's (before it queues p) and the stepper's first statement (WasmYield): from outside a drain, after a
   budget stop in this call, the queued work runs to the end first, so whatever comes next (an update, a spawn, a mail, a resume)
   lands where the native drain would have put it; inside a drain nothing. Only the last drain of a call keeps its stop. */
static void fic_wasm_yield_settle(void) {
  if (fic_sched_working || !fic_wy_waiting()) return;
  fic_wy_stopped = 0;
  fic_wy_unlimited = 1;
  fic_sched_enqueue(NULL);
  fic_wy_unlimited = 0;
}

/* fic_wasm_tick's loop: a budget stop left work queued (the timers still due wait for the next tick, after it) */
/* GUI-R4f2: fic_wy_hold_timers (set by the native reactor's fic_rx_out_yield, cleared when its call ends): no further timer runs in
   this call, so the host's sends from the port's subscriber come first, as Elm's subscriber runs inside the port's step */
static int fic_wy_hold_timers;
static int fic_wasm_yield_held(void) { return (fic_wy_hold_timers || fic_wy_waiting()) && !fic_sched_working; }

/* fic_wasm_next at depth 0: the call ends; -3 when the budget left work queued (the next call gets a new budget) */
static int fic_wasm_yield_more(void) {
  fic_wy_steps = 0;
  fic_wy_spent = 0;
  if (fic_wy_waiting() && !fic_sched_working) return 1;
  fic_wy_stopped = 0;
  return 0;
}

/* runs the queued work on a new budget; the next delay, or -3 again */
FIC_WASM_EXPORT("fic_wasm_continue") double fic_wasm_continue(void) {
  if (!fic_wasm_started || fic_wasm_stopping) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_continue: the program is not running");
  if (fic_wasm_depth != 0 || fic_sched_working) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_continue: called inside another call of the program");
  fic_wasm_depth++;
  fic_wy_stopped = 0;
  fic_sched_enqueue(NULL);
  fic_wasm_depth--;
  fflush(stdout);
  return fic_wasm_next();
}

/* runs the queued work to the end (before an outside event, so that Elm's order holds); FIC_E_INVALID inside a call */
/* (also run by the test export fic_wasm_finish, runtime/fic_wasm_vec.c) */
FIC_WASM_EXPORT("fic_wasm_yield_finish") int fic_wasm_yield_finish(void) {
  if (!fic_wasm_started || fic_wasm_stopping || fic_wasm_depth != 0 || fic_sched_working) return FIC_E_INVALID;
  fic_wasm_depth++;
  fic_wy_stopped = 0;
  fic_wy_unlimited = 1;
  fic_sched_enqueue(NULL);
  fic_wy_unlimited = 0;
  fic_wasm_depth--;
  fflush(stdout);
  return 0;
}

#ifdef FIC_PORTS_API_H
/* a held send (the shim delivers it after the queued work): its value is decoded now and dropped, so that send throws Elm's error
   at once; nothing runs. 0, or -2 with the error of fic_wasm_send (fic_wasm_error_code, fic_wasm_error) */
FIC_WASM_EXPORT("fic_wasm_check") double fic_wasm_check(int port, const char *json, size_t n) {
  fic_hv v;
  fic_word w;
  if (!fic_wasm_started || port < 0 || port >= fic_nmgr || fic_mgrs[port].kind != FIC_MGR_PORT_IN)
    return fic_wasm_fail(FIC_E_NO_PORT, "fic_wasm_check: no such incoming port");
  if (json == NULL || !fic_utf8_valid(json, n)) return fic_wasm_fail(FIC_E_INVALID, "fic_port_send_json: the text is not valid UTF-8");
  v = fic_hv_from_json(json, n);
  if (v == NULL) {                                                  /* as fic_port_send_json: Json.Decode.decodeString's error */
    fic_ref s = fic_str_new(n > 0 ? json : "", (int64_t)n), e = fic_jd_failure(fic_str_new("This is not valid JSON! Syntax error", 36), s);
    fic_sb b;
    double r;
    fic_sb_init(&b);
    fic_ets(&b, e);
    fic_sb_putn(&b, "", 1);
    r = fic_wasm_fail(FIC_E_DECODE, b.p);
    free(b.p);
    FIC_RC_DROP(e); FIC_RC_DROP(s);
    return r;
  }
  if (!fic_port_decoders[port](v, &w)) {
    int rc = fic_pd_refuse("", fic_port_descs[port], v);
    FIC_RC_DROP(v);
    return fic_wasm_fail(rc, fic_port_error());
  }
  FIC_RC_DROP(v);
  if (fic_mgrs[port].port_ref) FIC_RC_DROP(w.p);
  return 0;
}
#endif

/* drops the queued work (before fic_wasm_stop: the queue holds a count of each process) */
FIC_WASM_EXPORT("fic_wasm_yield_drop") int fic_wasm_yield_drop(void) {
  if (fic_wasm_depth != 0 || fic_sched_working) return FIC_E_INVALID;
  while (fic_rq_len != 0) {
    fic_ref q = fic_rq[fic_rq_head];
    fic_rq_head = (fic_rq_head + 1) % fic_rq_cap; fic_rq_len--;
    FIC_RC_DROP(q);
  }
  for (; fic_wy_a0 != fic_wy_na; fic_wy_a0++) { if (fic_wy_acts[fic_wy_a0].mail != NULL) FIC_RC_DROP(fic_wy_acts[fic_wy_a0].mail); FIC_RC_DROP(fic_wy_acts[fic_wy_a0].proc); }
  fic_wy_a0 = fic_wy_na = 0;
  while (fic_fxq_len != 0) { FIC_RC_DROP(fic_fxq[fic_fxq_head]); FIC_RC_DROP(fic_fxq[fic_fxq_head + 1]); fic_fxq_head += 2; fic_fxq_len -= 2; }
  fic_fxq_head = 0;
  if (fic_wy_fx_held) { fic_wy_fx_held = 0; fic_fx_active = 0; }
  fic_wy_stopped = 0;
  return 0;
}
#endif
