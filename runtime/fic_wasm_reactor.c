/* fic_wasm_reactor.c -- the WASM reactor build (W2; docs/WASM-DESIGN.md sections 1 and 2).
 *
 * `ficus make --output=NAME.mjs` compiles this unit, not the program's C: it includes the generated C (FIC_WASM_PROGRAM, the
 * absolute path of NAME.mjs.c) with three renames, so that the program's text is the same as for every other target:
 *   - `main` is renamed (a reactor has no main: the host calls the exports below);
 *   - FIC_HOST_MAIN is fic_wasm_host_main, so a program with ports or flags starts through fic_app_start with the host's flags;
 *   - the call `fic_sched_run();` in fic_main becomes `return fic_wasm_parked();`: fic_main returns to the host with the effect state
 *     alive instead of running the loop (and never tears it down). The definition `fic_sched_run(void)` keeps its body under
 *     another name. Both spellings go through the one function-like macro (an empty argument for the call, `void` for the
 *     definition, C99 6.10.3).
 * The host owns the loop. Every export that can run the program returns the next deadline as a delay: the milliseconds from now
 * until the earliest timer (0 under FIC_TIME, the virtual clock, which never waits), -1 when no timer is left, or -2 when the call
 * failed (then fic_wasm_error_code and fic_wasm_error give the code and the text, and fic_wasm_next the delay). The shim keeps one
 * setTimeout and replaces it after every call.
 * WASM-yield (runtime/fic_wasm_yield.h): -3 = the call stopped on its budget with work queued; the shim calls fic_wasm_continue later.
 * Re-entrancy (E3 D12): fic_wasm_send from inside an outgoing callback runs nested, as Elm's send does; fic_wasm_tick and
 * fic_wasm_start from inside any export are refused (FIC_E_INVALID).
 */
#define FIC_WASM_REACTOR 1                 /* WEB-misc: Time.here and getZoneName ask the host (Ficus.Mono.WebMisc.patchZone) */
/* W2b: two more renames, again without changing the program's text (runtime/fic_wasm_host.h):
 *   - fic_sched_bind_async, the entry of the bindings that wait (Process.sleep; kill and Concurrent cancel through it with NULL):
 *     its calls go to fic_wasm_bind_async, which takes the host bindings and passes the others on; its declaration and definition keep
 *     the native body as fic_sched_bind_async_native. The two are told apart by the first token of the first argument (pasted): the
 *     definition's is the type `fic_proc`, a call's is the variable `p` or `q` (an unknown name fails to compile: add it here).
 *   - with the event loop (FIC_WASM_LOOP, from WasmReactor.hasLoop): the call `fic_init();` that starts fic_main jumps, when
 *     fic_wasm_stop calls fic_main a second time, to a label right after the parked loop, so fic_main runs its own native teardown
 *     (fic_platform_teardown, the globals, fic_shutdown with FIC_STATS and FIC_DROP_ALL). C99 allows the jump over the
 *     initialisations (no variable length array is crossed).
 */
#define fic_sched_bind_async(x, y) FIC_WBA_##x, y)
#define FIC_WBA_fic_proc fic_sched_bind_async_native(fic_proc
#define FIC_WBA_p fic_wasm_bind_async(p
#define FIC_WBA_q fic_wasm_bind_async(q
static void fic_wasm_bind_async(void *p, void *b);
static int fic_wasm_stopping;
#define main fic_wasm_command_main
#define FIC_HOST_MAIN fic_wasm_host_main
#define fic_sched_run(x) fic_sched_run_##x
#define fic_sched_run_void fic_wasm_command_loop(void)
#if FIC_WASM_LOOP
#  define fic_sched_run_ return fic_wasm_parked(); fic_wasm_tail: (void)0
#  define fic_init(x) fic_init_##x
#  define fic_init_void fic_wasm_init_real(void)
#  define fic_init_ if (fic_wasm_stopping) goto fic_wasm_tail; fic_wasm_init_real()
#else
#  define fic_sched_run_ return fic_wasm_parked()
#endif
static int fic_wasm_parked(void) { return 0; }
static int fic_wasm_enter(const char *what);   /* R2 #5: the DOM exports' prologue (runtime/fic_wasm_entry.h, appended to the unit) */
static void fic_wasm_leave(void);
static int fic_wasm_running(void);
#include FIC_WASM_PROGRAM
#undef main
#undef fic_sched_run
#undef fic_sched_run_void
#undef fic_sched_run_
#undef fic_init
#undef fic_init_void
#undef fic_init_
#undef fic_sched_bind_async

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef FIC_PORTS_API_H                    /* a program without ports or flags: the codes of runtime/fic_ports_api.h */
enum { FIC_OK = 0, FIC_E_NO_PORT = -1, FIC_E_DECODE = -2, FIC_E_INVALID = -3, FIC_E_STOPPED = -4 };
#endif

#define FIC_WASM_EXPORT(n) __attribute__((export_name(n)))
#define FIC_WASM_IMPORT(n) __attribute__((import_module("ficus"), import_name(n)))

/* an outgoing port delivered a value: JSON text (UTF-8) of n bytes at p, and natt attachments at att (W3: the numeric Vectors of the
   payload, triples of 32 bit words (elem, data, length) for the placeholders "\udfffK" of the text), all valid for the call only */
FIC_WASM_IMPORT("port_out") void fic_host_port_out(int port, const char *p, size_t n, const uint32_t *att, size_t natt);

typedef struct fic_wasm_atts { uint32_t *a; size_t n, cap; } fic_wasm_atts;   /* W3 attachments: (elem, data, length) triples */
#ifdef FIC_PORTS_API_H
static char *fic_wasm_json_out(fic_hv v, size_t *n, fic_wasm_atts *t);  /* runtime/fic_wasm_vec.c, embedded after this file */
#define FIC_WASM_DESC(i) fic_port_descs[i]
#else
#define FIC_WASM_DESC(i) ""
#endif
#if defined(FIC_PORTS_API_H) && defined(FIC_SCHED_H)
static int fic_wasm_send_vectors(int port, const char *json, size_t n, fic_hv *hs, size_t nh);
#endif

static int fic_wasm_depth;                 /* exports in progress (nesting through outgoing callbacks) */
static int fic_wasm_started;
static int fic_wasm_err_code;
static char *fic_wasm_err_text;

static double fic_wasm_fail(int code, const char *text) {
  size_t n = strlen(text);
  free(fic_wasm_err_text);
  fic_wasm_err_text = (char *)malloc(n + 1);
  if (fic_wasm_err_text != NULL) memcpy(fic_wasm_err_text, text, n + 1);
  fic_wasm_err_code = code;
  return -2;
}

FIC_WASM_EXPORT("fic_wasm_error_code") int fic_wasm_error_code(void) { return fic_wasm_err_code; }
FIC_WASM_EXPORT("fic_wasm_error") const char *fic_wasm_error(void) { return fic_wasm_err_text != NULL ? fic_wasm_err_text : ""; }
FIC_WASM_EXPORT("fic_wasm_alloc") void *fic_wasm_alloc(size_t n) { return malloc(n != 0 ? n : 1); }
FIC_WASM_EXPORT("fic_wasm_free") void fic_wasm_free(void *p) { free(p); }

#ifdef FIC_SCHED_H
static int fic_wasm_yield_more(void);      /* WASM-yield: runtime/fic_wasm_yield.h, appended to the unit */
#endif
#ifdef FIC_FILE_H
static void fic_wf_sweep(void);            /* WEB-file: runtime/fic_wasm_file.h */
#endif

/* the next deadline as a delay (ms), or -1; WASM-yield: -3 when an outermost call stopped on its budget with work queued */
FIC_WASM_EXPORT("fic_wasm_next") double fic_wasm_next(void) {
#ifdef FIC_SCHED_H
  double d;
#ifdef FIC_BX_TABLE_H
  if (fic_wasm_depth == 0) fic_bx_live_sweep();       /* R2 #2: the global events the manager has decoded (runtime/fic_bx_live.h) */
#endif
#ifdef FIC_FILE_H
  if (fic_wasm_depth == 0) fic_wf_sweep();            /* WEB-file: the Files only the table still holds */
#endif
  if (fic_wasm_depth == 0 && fic_wasm_yield_more()) return -3;
  if (fic_tm_len == 0) return -1;
  if (fic_clock_virtual == 1) return 0;
  d = fic_tm[0].deadline - fic_loop_now();
  return d > 0 ? d : 0;
#else
  return -1;
#endif
}

#ifdef FIC_SCHED_H
static int fic_wasm_yield_held(void);      /* WASM-yield: runtime/fic_wasm_yield.h */
/* run the timers that are due (fic_sched_run's body without the wait); under FIC_TIME the clock first moves to the earliest
   deadline, so one tick runs one virtual instant */
static void fic_wasm_run_due(void) {
  fic_clock_init();
  if (fic_clock_virtual && fic_tm_len != 0 && fic_tm[0].deadline > fic_clock_vnow) fic_clock_vnow = fic_tm[0].deadline;
  while (fic_tm_len != 0 && fic_tm[0].deadline <= fic_loop_now() && !fic_wasm_yield_held()) {   /* WASM-yield: not past a stop */
    fic_timer t = fic_tm_pop_at(0);
    if (t.task == NULL) {                                           /* Process.sleep: resume the process with () */
      fic_proc *p = (fic_proc *)t.proc;
      p->timer = -1;
      if (p->root != FIC_NONE && p->root->tag == FIC_TAG_TASK_BIND) fic_sched_resume(p, fic_task_succeed(FIC_W_UNIT, 0));
      FIC_RC_DROP(t.proc);
    } else {                                                        /* setInterval: re-arm at now + period, then spawn the task */
      fic_ref task = t.task;
      fic_tm[fic_tm_len] = t; fic_tm[fic_tm_len].deadline = fic_loop_now() + t.period; fic_tm[fic_tm_len].seq = fic_tm_seq++;
      if (fic_tm_len == fic_tm_cap) abort();
      fic_tm_up(fic_tm_len++);
      FIC_RC_DUP(task);
      { fic_ref q = fic_sched_raw_spawn(task); FIC_RC_DROP(q); }
    }
  }
}
#endif

#ifdef FIC_PORTS_API_H
static fic_hv fic_wasm_flags;
static int fic_wasm_app_rc;

static void fic_wasm_out(void *env, fic_hv v) {
  size_t n;
  struct fic_wasm_atts t = { NULL, 0, 0 };
  char *j = fic_wasm_json_out(v, &n, &t);
  fflush(stdout);                                                   /* Debug.log text before the port message */
  fic_host_port_out((int)(intptr_t)env, j, n, t.a, t.n);
  free(j);
  free(t.a);
}

/* fic_main's host entry: fic_app_start with the host's flags, then the shim's one subscriber on each outgoing port */
int fic_wasm_host_main(void) {
  fic_hv f = fic_wasm_flags;
  fic_wasm_flags = NULL;
  fic_wasm_app_rc = fic_app_start(f);
  if (fic_wasm_app_rc != FIC_OK) return 1;
#ifdef FIC_SCHED_H
  { int i; for (i = 0; i < fic_nmgr; i++) if (fic_mgrs[i].kind == FIC_MGR_PORT_OUT) fic_port_subscribe(fic_mgrs[i].name, fic_wasm_out, (void *)(intptr_t)i); }
#endif
  return 0;
}
#endif

/* the ports as JSON: [[id, "name", "in" | "out", desc], ...] in the manager table's order (valid after fic_wasm_start); desc is the
   type description of an incoming port's payload (runtime/fic_ports.h fic_pd_explain; letters, digits, '_', ':' and '='), else null */
FIC_WASM_EXPORT("fic_wasm_ports") const char *fic_wasm_ports(void) {
  static char *text;
#ifdef FIC_SCHED_H
  size_t cap = 3, n = 0; int i;
  if (text != NULL) return text;
  for (i = 0; i < fic_nmgr; i++) cap += strlen(fic_mgrs[i].name) + 32 + (fic_mgrs[i].kind == FIC_MGR_PORT_IN ? strlen(FIC_WASM_DESC(i)) : 0);
  text = (char *)malloc(cap);
  if (text == NULL) abort();
  text[n++] = '[';
  for (i = 0; i < fic_nmgr; i++) {
    int k = fic_mgrs[i].kind;
    if (k != FIC_MGR_PORT_OUT && k != FIC_MGR_PORT_IN) continue;
    n += (size_t)sprintf(text + n, "%s[%d,\"%s\",\"%s\",%s%s%s]", n > 1 ? "," : "", i, fic_mgrs[i].name, k == FIC_MGR_PORT_OUT ? "out" : "in",
                         k == FIC_MGR_PORT_IN ? "\"" : "", k == FIC_MGR_PORT_IN ? FIC_WASM_DESC(i) : "null", k == FIC_MGR_PORT_IN ? "\"" : "");
  }
  text[n++] = ']'; text[n] = 0;
#else
  if (text == NULL) text = "[]";
#endif
  return text;
}

/* starts the program: flags is JSON text of n bytes, or given = 0 for none (JavaScript's undefined) */
FIC_WASM_EXPORT("fic_wasm_start") double fic_wasm_start(const char *flags, size_t n, int given) {
  int rc;
  if (fic_wasm_depth != 0 || fic_wasm_started) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_start: the program has started already");
  fic_wasm_started = 1;
#ifdef FIC_PORTS_API_H
  if (given) {
    fic_wasm_flags = fic_hv_from_json(flags, n);
    if (fic_wasm_flags == NULL) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_start: the flags are not valid JSON");
  }
#else
  (void)flags; (void)n; (void)given;
#endif
  fic_wasm_depth++;
  rc = fic_main();
  fic_wasm_depth--;
  fflush(stdout);
#ifdef FIC_PORTS_API_H
  if (fic_wasm_app_rc != FIC_OK) return fic_wasm_fail(fic_wasm_app_rc, fic_port_error());
#endif
  if (rc != 0) return fic_wasm_fail(FIC_E_STOPPED, "the program ended with a failure");
  return fic_wasm_next();
}

/* runs the timers that are due; refused inside another export */
FIC_WASM_EXPORT("fic_wasm_tick") double fic_wasm_tick(void) {
  if (!fic_wasm_started) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_tick: the program has not started");
  if (fic_wasm_depth != 0) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_tick: called inside another call of the program");
#ifdef FIC_SCHED_H
  fic_wasm_depth++;
  fic_wasm_run_due();
  fic_wasm_depth--;
#endif
  fflush(stdout);
  return fic_wasm_next();
}

/* sends the JSON text of n bytes at json to the incoming port `port` (an id of fic_wasm_ports); may run nested. W3: hs[0..nh) are the
   vectors of fic_wasm_vector_alloc for the placeholders of the text (consumed, also on failure; runtime/fic_wasm_vec.c) */
FIC_WASM_EXPORT("fic_wasm_send") double fic_wasm_send(int port, const char *json, size_t n, void **hs, size_t nh) {
#if defined(FIC_PORTS_API_H) && defined(FIC_SCHED_H)
  int rc;
  size_t k;
  if (!fic_wasm_started || port < 0 || port >= fic_nmgr || fic_mgrs[port].kind != FIC_MGR_PORT_IN) {
    for (k = 0; k < nh; k++) fic_hv_release((fic_hv)hs[k]);
    if (!fic_wasm_started) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_send: the program has not started");
    return fic_wasm_fail(FIC_E_NO_PORT, "fic_wasm_send: no such incoming port");
  }
  fic_wasm_depth++;
  rc = nh == 0 ? fic_port_send_json(fic_mgrs[port].name, json, n) : fic_wasm_send_vectors(port, json, n, (fic_hv *)hs, nh);
  fic_wasm_depth--;
  fflush(stdout);
  if (rc != FIC_OK) return fic_wasm_fail(rc, fic_port_error());
  return fic_wasm_next();
#else
  (void)port; (void)json; (void)n; (void)hs; (void)nh;
  return fic_wasm_fail(FIC_E_NO_PORT, "fic_wasm_send: the program has no incoming port");
#endif
}

/* W2b: runtime/fic_wasm_host.h follows (WasmReactor appends it): the host bindings, fic_wasm_complete, fic_wasm_stop */
