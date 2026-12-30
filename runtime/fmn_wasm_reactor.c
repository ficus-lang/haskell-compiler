/* fmn_wasm_reactor.c -- the WASM reactor build (W2; docs/WASM-DESIGN.md sections 1 and 2).
 *
 * `fmn make --output=NAME.mjs` compiles this unit, not the program's C: it includes the generated C (FMN_WASM_PROGRAM, the
 * absolute path of NAME.mjs.c) with three renames, so that the program's text is the same as for every other target:
 *   - `main` is renamed (a reactor has no main: the host calls the exports below);
 *   - FMN_HOST_MAIN is fmn_wasm_host_main, so a program with ports or flags starts through fmn_app_start with the host's flags;
 *   - the call `fmn_sched_run();` in fmn_main becomes `return fmn_wasm_parked();`: fmn_main returns to the host with the effect state
 *     alive instead of running the loop (and never tears it down). The definition `fmn_sched_run(void)` keeps its body under
 *     another name. Both spellings go through the one function-like macro (an empty argument for the call, `void` for the
 *     definition, C99 6.10.3).
 * The host owns the loop. Every export that can run the program returns the next deadline as a delay: the milliseconds from now
 * until the earliest timer (0 under FMN_TIME, the virtual clock, which never waits), -1 when no timer is left, or -2 when the call
 * failed (then fmn_wasm_error_code and fmn_wasm_error give the code and the text, and fmn_wasm_next the delay). The shim keeps one
 * setTimeout and replaces it after every call.
 * WASM-yield (runtime/fmn_wasm_yield.h): -3 = the call stopped on its budget with work queued; the shim calls fmn_wasm_continue later.
 * Re-entrancy (E3 D12): fmn_wasm_send from inside an outgoing callback runs nested, as Elm's send does; fmn_wasm_tick and
 * fmn_wasm_start from inside any export are refused (FMN_E_INVALID).
 */
#define FMN_WASM_REACTOR 1                 /* WEB-misc: Time.here and getZoneName ask the host (Firmiana.Mono.WebMisc.patchZone) */
/* W2b: two more renames, again without changing the program's text (runtime/fmn_wasm_host.h):
 *   - fmn_sched_bind_async, the entry of the bindings that wait (Process.sleep; kill and Concurrent cancel through it with NULL):
 *     its calls go to fmn_wasm_bind_async, which takes the host bindings and passes the others on; its declaration and definition keep
 *     the native body as fmn_sched_bind_async_native. The two are told apart by the first token of the first argument (pasted): the
 *     definition's is the type `fmn_proc`, a call's is the variable `p` or `q` (an unknown name fails to compile: add it here).
 *   - with the event loop (FMN_WASM_LOOP, from WasmReactor.hasLoop): the call `fmn_init();` that starts fmn_main jumps, when
 *     fmn_wasm_stop calls fmn_main a second time, to a label right after the parked loop, so fmn_main runs its own native teardown
 *     (fmn_platform_teardown, the globals, fmn_shutdown with FMN_STATS and FMN_DROP_ALL). C99 allows the jump over the
 *     initialisations (no variable length array is crossed).
 */
#define fmn_sched_bind_async(x, y) FMN_WBA_##x, y)
#define FMN_WBA_fmn_proc fmn_sched_bind_async_native(fmn_proc
#define FMN_WBA_p fmn_wasm_bind_async(p
#define FMN_WBA_q fmn_wasm_bind_async(q
static void fmn_wasm_bind_async(void *p, void *b);
static int fmn_wasm_stopping;
#define main fmn_wasm_command_main
#define FMN_HOST_MAIN fmn_wasm_host_main
#define fmn_sched_run(x) fmn_sched_run_##x
#define fmn_sched_run_void fmn_wasm_command_loop(void)
#if FMN_WASM_LOOP
#  define fmn_sched_run_ return fmn_wasm_parked(); fmn_wasm_tail: (void)0
#  define fmn_init(x) fmn_init_##x
#  define fmn_init_void fmn_wasm_init_real(void)
#  define fmn_init_ if (fmn_wasm_stopping) goto fmn_wasm_tail; fmn_wasm_init_real()
#else
#  define fmn_sched_run_ return fmn_wasm_parked()
#endif
static int fmn_wasm_parked(void) { return 0; }
static int fmn_wasm_enter(const char *what);   /* R2 #5: the DOM exports' prologue (runtime/fmn_wasm_entry.h, appended to the unit) */
static void fmn_wasm_leave(void);
static int fmn_wasm_running(void);
#include FMN_WASM_PROGRAM
#undef main
#undef fmn_sched_run
#undef fmn_sched_run_void
#undef fmn_sched_run_
#undef fmn_init
#undef fmn_init_void
#undef fmn_init_
#undef fmn_sched_bind_async

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef FMN_PORTS_API_H                    /* a program without ports or flags: the codes of runtime/fmn_ports_api.h */
enum { FMN_OK = 0, FMN_E_NO_PORT = -1, FMN_E_DECODE = -2, FMN_E_INVALID = -3, FMN_E_STOPPED = -4 };
#endif

#define FMN_WASM_EXPORT(n) __attribute__((export_name(n)))
#define FMN_WASM_IMPORT(n) __attribute__((import_module("firmiana"), import_name(n)))

/* an outgoing port delivered a value: JSON text (UTF-8) of n bytes at p, and natt attachments at att (W3: the numeric Vectors of the
   payload, triples of 32 bit words (elem, data, length) for the placeholders "\udfffK" of the text), all valid for the call only */
FMN_WASM_IMPORT("port_out") void fmn_host_port_out(int port, const char *p, size_t n, const uint32_t *att, size_t natt);

typedef struct fmn_wasm_atts { uint32_t *a; size_t n, cap; } fmn_wasm_atts;   /* W3 attachments: (elem, data, length) triples */
#ifdef FMN_PORTS_API_H
static char *fmn_wasm_json_out(fmn_hv v, size_t *n, fmn_wasm_atts *t);  /* runtime/fmn_wasm_vec.c, embedded after this file */
#define FMN_WASM_DESC(i) fmn_port_descs[i]
#else
#define FMN_WASM_DESC(i) ""
#endif
#if defined(FMN_PORTS_API_H) && defined(FMN_SCHED_H)
static int fmn_wasm_send_vectors(int port, const char *json, size_t n, fmn_hv *hs, size_t nh);
#endif

static int fmn_wasm_depth;                 /* exports in progress (nesting through outgoing callbacks) */
static int fmn_wasm_started;
static int fmn_wasm_err_code;
static char *fmn_wasm_err_text;

static double fmn_wasm_fail(int code, const char *text) {
  size_t n = strlen(text);
  free(fmn_wasm_err_text);
  fmn_wasm_err_text = (char *)malloc(n + 1);
  if (fmn_wasm_err_text != NULL) memcpy(fmn_wasm_err_text, text, n + 1);
  fmn_wasm_err_code = code;
  return -2;
}

FMN_WASM_EXPORT("fmn_wasm_error_code") int fmn_wasm_error_code(void) { return fmn_wasm_err_code; }
FMN_WASM_EXPORT("fmn_wasm_error") const char *fmn_wasm_error(void) { return fmn_wasm_err_text != NULL ? fmn_wasm_err_text : ""; }
FMN_WASM_EXPORT("fmn_wasm_alloc") void *fmn_wasm_alloc(size_t n) { return malloc(n != 0 ? n : 1); }
FMN_WASM_EXPORT("fmn_wasm_free") void fmn_wasm_free(void *p) { free(p); }

#ifdef FMN_SCHED_H
static int fmn_wasm_yield_more(void);      /* WASM-yield: runtime/fmn_wasm_yield.h, appended to the unit */
#endif
#ifdef FMN_FILE_H
static void fmn_wf_sweep(void);            /* WEB-file: runtime/fmn_wasm_file.h */
#endif

/* the next deadline as a delay (ms), or -1; WASM-yield: -3 when an outermost call stopped on its budget with work queued */
FMN_WASM_EXPORT("fmn_wasm_next") double fmn_wasm_next(void) {
#ifdef FMN_SCHED_H
  double d;
#ifdef FMN_BX_TABLE_H
  if (fmn_wasm_depth == 0) fmn_bx_live_sweep();       /* R2 #2: the global events the manager has decoded (runtime/fmn_bx_live.h) */
#endif
#ifdef FMN_FILE_H
  if (fmn_wasm_depth == 0) fmn_wf_sweep();            /* WEB-file: the Files only the table still holds */
#endif
  if (fmn_wasm_depth == 0 && fmn_wasm_yield_more()) return -3;
  if (fmn_tm_len == 0) return -1;
  if (fmn_clock_virtual == 1) return 0;
  d = fmn_tm[0].deadline - fmn_loop_now();
  return d > 0 ? d : 0;
#else
  return -1;
#endif
}

#ifdef FMN_SCHED_H
static int fmn_wasm_yield_held(void);      /* WASM-yield: runtime/fmn_wasm_yield.h */
/* run the timers that are due (fmn_sched_run's body without the wait); under FMN_TIME the clock first moves to the earliest
   deadline, so one tick runs one virtual instant */
static void fmn_wasm_run_due(void) {
  fmn_clock_init();
  if (fmn_clock_virtual && fmn_tm_len != 0 && fmn_tm[0].deadline > fmn_clock_vnow) fmn_clock_vnow = fmn_tm[0].deadline;
  while (fmn_tm_len != 0 && fmn_tm[0].deadline <= fmn_loop_now() && !fmn_wasm_yield_held()) {   /* WASM-yield: not past a stop */
    fmn_timer t = fmn_tm_pop_at(0);
    if (t.task == NULL) {                                           /* Process.sleep: resume the process with () */
      fmn_proc *p = (fmn_proc *)t.proc;
      p->timer = -1;
      if (p->root != FMN_NONE && p->root->tag == FMN_TAG_TASK_BIND) fmn_sched_resume(p, fmn_task_succeed(FMN_W_UNIT, 0));
      FMN_RC_DROP(t.proc);
    } else {                                                        /* setInterval: re-arm at now + period, then spawn the task */
      fmn_ref task = t.task;
      fmn_tm[fmn_tm_len] = t; fmn_tm[fmn_tm_len].deadline = fmn_loop_now() + t.period; fmn_tm[fmn_tm_len].seq = fmn_tm_seq++;
      if (fmn_tm_len == fmn_tm_cap) abort();
      fmn_tm_up(fmn_tm_len++);
      FMN_RC_DUP(task);
      { fmn_ref q = fmn_sched_raw_spawn(task); FMN_RC_DROP(q); }
    }
  }
}
#endif

#ifdef FMN_PORTS_API_H
static fmn_hv fmn_wasm_flags;
static int fmn_wasm_app_rc;

static void fmn_wasm_out(void *env, fmn_hv v) {
  size_t n;
  struct fmn_wasm_atts t = { NULL, 0, 0 };
  char *j = fmn_wasm_json_out(v, &n, &t);
  fflush(stdout);                                                   /* Debug.log text before the port message */
  fmn_host_port_out((int)(intptr_t)env, j, n, t.a, t.n);
  free(j);
  free(t.a);
}

/* fmn_main's host entry: fmn_app_start with the host's flags, then the shim's one subscriber on each outgoing port */
int fmn_wasm_host_main(void) {
  fmn_hv f = fmn_wasm_flags;
  fmn_wasm_flags = NULL;
  fmn_wasm_app_rc = fmn_app_start(f);
  if (fmn_wasm_app_rc != FMN_OK) return 1;
#ifdef FMN_SCHED_H
  { int i; for (i = 0; i < fmn_nmgr; i++) if (fmn_mgrs[i].kind == FMN_MGR_PORT_OUT) fmn_port_subscribe(fmn_mgrs[i].name, fmn_wasm_out, (void *)(intptr_t)i); }
#endif
  return 0;
}
#endif

/* the ports as JSON: [[id, "name", "in" | "out", desc], ...] in the manager table's order (valid after fmn_wasm_start); desc is the
   type description of an incoming port's payload (runtime/fmn_ports.h fmn_pd_explain; letters, digits, '_', ':' and '='), else null */
FMN_WASM_EXPORT("fmn_wasm_ports") const char *fmn_wasm_ports(void) {
  static char *text;
#ifdef FMN_SCHED_H
  size_t cap = 3, n = 0; int i;
  if (text != NULL) return text;
  for (i = 0; i < fmn_nmgr; i++) cap += strlen(fmn_mgrs[i].name) + 32 + (fmn_mgrs[i].kind == FMN_MGR_PORT_IN ? strlen(FMN_WASM_DESC(i)) : 0);
  text = (char *)malloc(cap);
  if (text == NULL) fmn_oom();
  text[n++] = '[';
  for (i = 0; i < fmn_nmgr; i++) {
    int k = fmn_mgrs[i].kind;
    if (k != FMN_MGR_PORT_OUT && k != FMN_MGR_PORT_IN) continue;
    n += (size_t)sprintf(text + n, "%s[%d,\"%s\",\"%s\",%s%s%s]", n > 1 ? "," : "", i, fmn_mgrs[i].name, k == FMN_MGR_PORT_OUT ? "out" : "in",
                         k == FMN_MGR_PORT_IN ? "\"" : "", k == FMN_MGR_PORT_IN ? FMN_WASM_DESC(i) : "null", k == FMN_MGR_PORT_IN ? "\"" : "");
  }
  text[n++] = ']'; text[n] = 0;
#else
  if (text == NULL) text = "[]";
#endif
  return text;
}

/* starts the program: flags is JSON text of n bytes, or given = 0 for none (JavaScript's undefined) */
FMN_WASM_EXPORT("fmn_wasm_start") double fmn_wasm_start(const char *flags, size_t n, int given) {
  int rc;
  if (fmn_wasm_depth != 0 || fmn_wasm_started) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_start: the program has started already");
  fmn_wasm_started = 1;
#ifdef FMN_PORTS_API_H
  if (given) {
    fmn_wasm_flags = fmn_hv_from_json(flags, n);
    if (fmn_wasm_flags == NULL) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_start: the flags are not valid JSON");
  }
#else
  (void)flags; (void)n; (void)given;
#endif
  fmn_wasm_depth++;
  rc = fmn_main();
  fmn_wasm_depth--;
  fflush(stdout);
#ifdef FMN_PORTS_API_H
  if (fmn_wasm_app_rc != FMN_OK) return fmn_wasm_fail(fmn_wasm_app_rc, fmn_port_error());
#endif
  if (rc != 0) return fmn_wasm_fail(FMN_E_STOPPED, "the program ended with a failure");
  return fmn_wasm_next();
}

/* runs the timers that are due; refused inside another export */
FMN_WASM_EXPORT("fmn_wasm_tick") double fmn_wasm_tick(void) {
  if (!fmn_wasm_started) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_tick: the program has not started");
  if (fmn_wasm_depth != 0) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_tick: called inside another call of the program");
#ifdef FMN_SCHED_H
  fmn_wasm_depth++;
  fmn_wasm_run_due();
  fmn_wasm_depth--;
#endif
  fflush(stdout);
  return fmn_wasm_next();
}

/* sends the JSON text of n bytes at json to the incoming port `port` (an id of fmn_wasm_ports); may run nested. W3: hs[0..nh) are the
   vectors of fmn_wasm_vector_alloc for the placeholders of the text (consumed, also on failure; runtime/fmn_wasm_vec.c) */
FMN_WASM_EXPORT("fmn_wasm_send") double fmn_wasm_send(int port, const char *json, size_t n, void **hs, size_t nh) {
#if defined(FMN_PORTS_API_H) && defined(FMN_SCHED_H)
  int rc;
  size_t k;
  if (!fmn_wasm_started || port < 0 || port >= fmn_nmgr || fmn_mgrs[port].kind != FMN_MGR_PORT_IN) {
    for (k = 0; k < nh; k++) fmn_hv_release((fmn_hv)hs[k]);
    if (!fmn_wasm_started) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_send: the program has not started");
    return fmn_wasm_fail(FMN_E_NO_PORT, "fmn_wasm_send: no such incoming port");
  }
  fmn_wasm_depth++;
  rc = nh == 0 ? fmn_port_send_json(fmn_mgrs[port].name, json, n) : fmn_wasm_send_vectors(port, json, n, (fmn_hv *)hs, nh);
  fmn_wasm_depth--;
  fflush(stdout);
  if (rc != FMN_OK) return fmn_wasm_fail(rc, fmn_port_error());
  return fmn_wasm_next();
#else
  (void)port; (void)json; (void)n; (void)hs; (void)nh;
  return fmn_wasm_fail(FMN_E_NO_PORT, "fmn_wasm_send: the program has no incoming port");
#endif
}

/* W2b: runtime/fmn_wasm_host.h follows (WasmReactor appends it): the host bindings, fmn_wasm_complete, fmn_wasm_stop */
