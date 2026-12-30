/* fmn_wasm_yield.h -- WASM-yield: the reactor's drain stops on a budget, so a page stays responsive during long work (appended to the
 * reactor unit after fmn_wasm_host.h by WasmReactor; native C is unchanged).
 *
 * The drain of fmn_sched_enqueue is the only place that steps processes (Firmiana.Mono.Concurrent F5). For a reactor build,
 * WasmYield.patchProgram changes it in the program's C: the loop runs while there is a process (else the next deferred action,
 * fmn_wasm_yield_next) and `fmn_wasm_yield_go()` allows another step; `fmn_sched_enqueue(NULL)` drains without queueing anything.
 * Native order inside one call: after a stop, what comes next from outside a drain must not run ahead of the queued work. The
 * managers' spawns and effect mails are deferred actions (fmn_wasm_yield_defer), fmn_platform_enqueue's batch loop stays active
 * (fmn_wasm_yield_fx_wait), and any other enqueue from outside, or an update (fmn_app_step), settles the work first.
 *
 * The budget is per export call (outermost: fmn_wasm_depth 0). It is spent by steps: a step runs one process until it waits, so its
 * length is the program's. Real clock: the slice ends when FMN_WASM_SLICE_MS ms have passed since the call's first step, read every
 * FMN_WASM_CHECK steps (the clock is a host import). Virtual clock (FMN_TIME): the slice is FMN_WASM_VSTEPS steps, so the stopping
 * points are deterministic. A slice always runs at least one step. Tests: FMN_WASM_YIELD_STEPS=N (env) forces N steps per slice on
 * either clock; FMN_WASM_YIELD_MS=X sets the slice; X = 0 turns yielding off.
 *
 * When the budget runs out with work queued, the queue is left as it is (Elm's FIFO order) and the export returns -3 (fmn_wasm_next);
 * the shim calls fmn_wasm_continue from a later macrotask (a MessageChannel post; setImmediate under node), with a new budget.
 * Elm's order of outside events: while work is queued the shim holds every event that would call in (a port send, a DOM event's
 * message, a timer tick, a host answer, ...) and runs them in order once the work has ended, as after Elm's synchronous drain.
 * fmn_wasm_yield_finish (the queued work to the end at once) is the fallback for an entry that is not held, and for the test
 * export fmn_wasm_finish; fmn_wasm_yield_drop is for app.stop().
 * Work queued at a stop that was not the budget's (IO-a's Cli.exit) is not continued: -3 needs fmn_wy_stopped or deferred work.
 */
#ifdef FMN_SCHED_H
#include <time.h>

#ifndef FMN_WASM_SLICE_MS
#  define FMN_WASM_SLICE_MS 8.0       /* half a 60 Hz frame */
#endif
#ifndef FMN_WASM_CHECK
#  define FMN_WASM_CHECK 16           /* steps between clock reads */
#endif
#ifndef FMN_WASM_VSTEPS
#  define FMN_WASM_VSTEPS 4096        /* steps per slice under FMN_TIME */
#endif

static int fmn_wy_ready;              /* the settings were read */
static long fmn_wy_max;               /* > 0: a step budget */
static double fmn_wy_slice;           /* else: the slice in ms (<= 0: no yielding) */
static long fmn_wy_steps;             /* steps of this call */
static double fmn_wy_start;           /* the clock at the call's first step */
static int fmn_wy_spent;              /* the budget of this call has run out */
static int fmn_wy_stopped;            /* a drain stopped on the budget with work queued */
static int fmn_wy_unlimited;          /* fmn_wasm_yield_finish runs */
/* the deferred actions (fmn_wasm_yield_defer), in order: a mail for a process (proc counted), or a process to queue (mail NULL) */
typedef struct { fmn_ref proc, mail; } fmn_wy_act;
static fmn_wy_act *fmn_wy_acts; static size_t fmn_wy_a0, fmn_wy_na, fmn_wy_capa;
static int fmn_wy_fx_held;            /* fmn_platform_enqueue's batch loop is suspended (fmn_fx_active stays 1) */
static int fmn_wy_in_fx;              /* the drain dispatches a resumed batch: its mails are deferred, one at a time */

/* work is waiting for later: the queue a budget stop left, deferred actions, or suspended effect batches */
static int fmn_wy_waiting(void) { return (fmn_wy_stopped && fmn_rq_len != 0) || fmn_wy_a0 != fmn_wy_na || (fmn_wy_fx_held && fmn_fxq_len != 0); }

/* the first statement of fmn_platform_enqueue's batch loop, and the test after it (WasmYield): while work waits (or while the drain
   resumes the loop), the loop is left with fmn_fx_active set, as natively while its drains (and the deferred mails) still run: the
   updates of those drains queue their batches, and the drain takes them when its queue is empty */
static int fmn_wasm_yield_fx_wait(void) {
  if (fmn_wy_in_fx || (!fmn_sched_working && fmn_wy_waiting())) { fmn_wy_fx_held = 1; return 1; }
  return 0;
}

/* the runtime's multi-action loops (fmn_platform_setup: proc to queue, mail NULL; fmn_platform_dispatch: the effects mail): from
   outside a drain, while work waits, the action waits behind it (the drain takes it where the native drain would have returned) */
static void fmn_wasm_yield_defer(fmn_ref proc, fmn_ref mail) {
  if (fmn_wy_in_fx || (!fmn_sched_working && fmn_wy_waiting())) {
    if (fmn_wy_na == fmn_wy_capa) {
      size_t cap = fmn_wy_capa == 0 ? 16 : fmn_wy_capa * 2;
      fmn_wy_act *a = (fmn_wy_act *)realloc(fmn_wy_acts, cap * sizeof(fmn_wy_act));
      if (a == NULL) fmn_oom();
      fmn_wy_acts = a; fmn_wy_capa = cap;
    }
    if (mail != NULL) FMN_RC_DUP(proc);
    fmn_wy_acts[fmn_wy_na].proc = proc; fmn_wy_acts[fmn_wy_na].mail = mail; fmn_wy_na++;
    return;
  }
  if (mail != NULL) fmn_sched_raw_send(proc, mail); else fmn_sched_enqueue(proc);
}

/* R2 #1 (WasmYieldO9): an FX mail for proc waits among the deferred actions, so its manager's dispatch is under way (Concurrent's O9) */
static FMN_UNUSED int fmn_wasm_yield_fx_to(fmn_ref proc) {
  size_t i;
  for (i = fmn_wy_a0; i < fmn_wy_na; i++)
    if (fmn_wy_acts[i].proc == proc && fmn_wy_acts[i].mail != NULL && ((fmn_mail *)fmn_wy_acts[i].mail)->kind == FMN_MAIL_FX) return 1;
  return 0;
}

/* the patched drain's first condition: a process is queued, else the next deferred action is taken (inside the drain it only
   queues) until one queues something */
static int fmn_wasm_yield_next(void) {
  while (fmn_rq_len == 0) {
    if (fmn_wy_a0 != fmn_wy_na) {
      fmn_wy_act a = fmn_wy_acts[fmn_wy_a0++];
      if (fmn_wy_a0 == fmn_wy_na) fmn_wy_a0 = fmn_wy_na = 0;
      if (a.mail != NULL) { fmn_sched_raw_send(a.proc, a.mail); FMN_RC_DROP(a.proc); }
      else fmn_sched_enqueue(a.proc);
    } else if (fmn_wy_fx_held && fmn_fxq_len != 0) {               /* the next batch: fmn_platform_enqueue's loop body */
      fmn_ref c = fmn_fxq[fmn_fxq_head], s = fmn_fxq[fmn_fxq_head + 1];
      fmn_fxq_head += 2; fmn_fxq_len -= 2;
      if (fmn_fxq_len == 0) fmn_fxq_head = 0;
      fmn_wy_in_fx = 1;
      fmn_platform_dispatch(c, s);
      fmn_wy_in_fx = 0;
      FMN_RC_DROP(c); FMN_RC_DROP(s);
    } else {
      if (fmn_wy_fx_held) { fmn_wy_fx_held = 0; fmn_fx_active = 0; }  /* the loop's end */
      break;
    }
  }
  return fmn_rq_len != 0;
}

static double fmn_wy_clock(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec * 1e3 + (double)ts.tv_nsec / 1e6;
}

static void fmn_wy_config(void) {
  const char *s = getenv("FMN_WASM_YIELD_STEPS");
  fmn_clock_init();
  fmn_wy_ready = 1;
  fmn_wy_slice = FMN_WASM_SLICE_MS;
  if (s != NULL && *s != 0) fmn_wy_max = strtol(s, NULL, 10);
  else if (fmn_clock_virtual == 1) fmn_wy_max = FMN_WASM_VSTEPS;
  s = getenv("FMN_WASM_YIELD_MS");
  if (s != NULL && *s != 0) { fmn_wy_slice = strtod(s, NULL); if (fmn_wy_slice <= 0) fmn_wy_max = 0; }
}

/* the patched drain's condition: may another step run in this call? */
static int fmn_wasm_yield_go(void) {
  if (fmn_wy_unlimited) return 1;
  if (fmn_wy_spent) { fmn_wy_stopped = 1; return 0; }
  if (!fmn_wy_ready) fmn_wy_config();
  if (fmn_wy_max > 0) {
    if (fmn_wy_steps < fmn_wy_max) { fmn_wy_steps++; return 1; }
  } else {
    if (fmn_wy_slice <= 0) return 1;
    if (fmn_wy_steps == 0) fmn_wy_start = fmn_wy_clock();
    else if (fmn_wy_steps % FMN_WASM_CHECK == 0 && fmn_wy_clock() - fmn_wy_start >= fmn_wy_slice) goto spent;
    fmn_wy_steps++;
    return 1;
  }
spent:
  fmn_wy_spent = 1;
  fmn_wy_stopped = 1;
  return 0;
}

/* the patched fmn_sched_enqueue's (before it queues p) and the stepper's first statement (WasmYield): from outside a drain, after a
   budget stop in this call, the queued work runs to the end first, so whatever comes next (an update, a spawn, a mail, a resume)
   lands where the native drain would have put it; inside a drain nothing. Only the last drain of a call keeps its stop. */
static void fmn_wasm_yield_settle(void) {
  if (fmn_sched_working || !fmn_wy_waiting()) return;
  fmn_wy_stopped = 0;
  fmn_wy_unlimited = 1;
  fmn_sched_enqueue(NULL);
  fmn_wy_unlimited = 0;
}

/* fmn_wasm_tick's loop: a budget stop left work queued (the timers still due wait for the next tick, after it) */
/* GUI-R4f2: fmn_wy_hold_timers (set by the native reactor's fmn_rx_out_yield, cleared when its call ends): no further timer runs in
   this call, so the host's sends from the port's subscriber come first, as Elm's subscriber runs inside the port's step */
static int fmn_wy_hold_timers;
static int fmn_wasm_yield_held(void) { return (fmn_wy_hold_timers || fmn_wy_waiting()) && !fmn_sched_working; }

/* fmn_wasm_next at depth 0: the call ends; -3 when the budget left work queued (the next call gets a new budget) */
static int fmn_wasm_yield_more(void) {
  fmn_wy_steps = 0;
  fmn_wy_spent = 0;
  if (fmn_wy_waiting() && !fmn_sched_working) return 1;
  fmn_wy_stopped = 0;
  return 0;
}

/* runs the queued work on a new budget; the next delay, or -3 again */
FMN_WASM_EXPORT("fmn_wasm_continue") double fmn_wasm_continue(void) {
  if (!fmn_wasm_started || fmn_wasm_stopping) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_continue: the program is not running");
  if (fmn_wasm_depth != 0 || fmn_sched_working) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_continue: called inside another call of the program");
  fmn_wasm_depth++;
  fmn_wy_stopped = 0;
  fmn_sched_enqueue(NULL);
  fmn_wasm_depth--;
  fflush(stdout);
  return fmn_wasm_next();
}

/* runs the queued work to the end (before an outside event, so that Elm's order holds); FMN_E_INVALID inside a call */
/* (also run by the test export fmn_wasm_finish, runtime/fmn_wasm_vec.c) */
FMN_WASM_EXPORT("fmn_wasm_yield_finish") int fmn_wasm_yield_finish(void) {
  if (!fmn_wasm_started || fmn_wasm_stopping || fmn_wasm_depth != 0 || fmn_sched_working) return FMN_E_INVALID;
  fmn_wasm_depth++;
  fmn_wy_stopped = 0;
  fmn_wy_unlimited = 1;
  fmn_sched_enqueue(NULL);
  fmn_wy_unlimited = 0;
  fmn_wasm_depth--;
  fflush(stdout);
  return 0;
}

#ifdef FMN_PORTS_API_H
/* a held send (the shim delivers it after the queued work): its value is decoded now and dropped, so that send throws Elm's error
   at once; nothing runs. 0, or -2 with the error of fmn_wasm_send (fmn_wasm_error_code, fmn_wasm_error) */
FMN_WASM_EXPORT("fmn_wasm_check") double fmn_wasm_check(int port, const char *json, size_t n) {
  fmn_hv v;
  fmn_word w;
  if (!fmn_wasm_started || port < 0 || port >= fmn_nmgr || fmn_mgrs[port].kind != FMN_MGR_PORT_IN)
    return fmn_wasm_fail(FMN_E_NO_PORT, "fmn_wasm_check: no such incoming port");
  if (json == NULL || !fmn_utf8_valid(json, n)) return fmn_wasm_fail(FMN_E_INVALID, "fmn_port_send_json: the text is not valid UTF-8");
  v = fmn_hv_from_json(json, n);
  if (v == NULL) {                                                  /* as fmn_port_send_json: Json.Decode.decodeString's error */
    fmn_ref s = fmn_str_new(n > 0 ? json : "", (int64_t)n), e = fmn_jd_failure(fmn_str_new("This is not valid JSON! Syntax error", 36), s);
    fmn_sb b;
    double r;
    fmn_sb_init(&b);
    fmn_ets(&b, e);
    fmn_sb_putn(&b, "", 1);
    r = fmn_wasm_fail(FMN_E_DECODE, b.p);
    free(b.p);
    FMN_RC_DROP(e); FMN_RC_DROP(s);
    return r;
  }
  if (!fmn_port_decoders[port](v, &w)) {
    int rc = fmn_pd_refuse("", fmn_port_descs[port], v);
    FMN_RC_DROP(v);
    return fmn_wasm_fail(rc, fmn_port_error());
  }
  FMN_RC_DROP(v);
  if (fmn_mgrs[port].port_ref) FMN_RC_DROP(w.p);
  return 0;
}
#endif

/* drops the queued work (before fmn_wasm_stop: the queue holds a count of each process) */
FMN_WASM_EXPORT("fmn_wasm_yield_drop") int fmn_wasm_yield_drop(void) {
  if (fmn_wasm_depth != 0 || fmn_sched_working) return FMN_E_INVALID;
  while (fmn_rq_len != 0) {
    fmn_ref q = fmn_rq[fmn_rq_head];
    fmn_rq_head = (fmn_rq_head + 1) % fmn_rq_cap; fmn_rq_len--;
    FMN_RC_DROP(q);
  }
  for (; fmn_wy_a0 != fmn_wy_na; fmn_wy_a0++) { if (fmn_wy_acts[fmn_wy_a0].mail != NULL) FMN_RC_DROP(fmn_wy_acts[fmn_wy_a0].mail); FMN_RC_DROP(fmn_wy_acts[fmn_wy_a0].proc); }
  fmn_wy_a0 = fmn_wy_na = 0;
  while (fmn_fxq_len != 0) { FMN_RC_DROP(fmn_fxq[fmn_fxq_head]); FMN_RC_DROP(fmn_fxq[fmn_fxq_head + 1]); fmn_fxq_head += 2; fmn_fxq_len -= 2; }
  fmn_fxq_head = 0;
  if (fmn_wy_fx_held) { fmn_wy_fx_held = 0; fmn_fx_active = 0; }
  fmn_wy_stopped = 0;
  return 0;
}
#endif
