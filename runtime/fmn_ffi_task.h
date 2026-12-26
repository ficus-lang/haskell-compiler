/* fmn_ffi_task.h: the support of synchronous `extern task` declarations (Firmiana FFI-e1, docs/FFI-DESIGN.md FFI-D6, FFI-D7).

   The compiler writes one helper per extern task (Firmiana.Mono.ExternTask): it keeps the arguments in a closure and runs the shim as a
   step of the process. This file is emitted after the scheduler in every program that has an extern task.

   FFI-D7: a synchronous extern runs inside a step of the scheduler, so it must not call fmn_port_send or fmn_port_send_json (a nested update would replace the model under a running task). Debug builds (NDEBUG not defined) keep the symbol of
   the running extern in fmn_ffi_in_extern, and those entries (runtime/fmn_ffi_task_ports.h) end the program with a message when it is
   set. Release builds (-DNDEBUG) do not check. A runtime entry added later (IO's loop, E3's thread safe post) calls fmn_ffi_reentry. */

#ifndef FMN_MT
static const char *fmn_ffi_in_extern;   /* the C symbol of the synchronous extern that runs now (debug builds), else NULL */
#else
static FMN_TLS const char *fmn_ffi_in_extern;   /* the same, per thread: a worker runs the synchronous externs of its domains (T1c-3) */
#endif

#ifndef NDEBUG
#define FMN_FFI_ENTER(sym) (fmn_ffi_in_extern = (sym))
#define FMN_FFI_LEAVE() (fmn_ffi_in_extern = NULL)
#else
#define FMN_FFI_ENTER(sym) ((void)(sym))
#define FMN_FFI_LEAVE() ((void)0)
#endif

#ifndef FMN_MT
#else
/* T1c-3 review RN1: the host entries (fmn_port_send, fmn_port_send_json, fmn_ffi_on_cancel) change state of the loop thread: debug builds
   refuse them on a worker, also from a pure extern, which sets no mark. The value builders are right there (the worker's own pool) */
static FMN_UNUSED void fmn_ffi_worker_check(const char *entry) {
#ifndef NDEBUG
  if (fmn_mt_self != 0) {
    fmn_mt_crash_flush();
    fprintf(stderr, "%s was called on a worker thread, by an extern that a Concurrent process runs: only the thread that runs the program's"
            " update may call it; complete an asynchronous extern task or post work with fmn_post instead (FFI-D7)\n", entry);
    exit(1);
  }
#else
  (void)entry;
#endif
}

#endif
static FMN_UNUSED void fmn_ffi_reentry(const char *entry) {
  if (fmn_ffi_in_extern != NULL) {
#ifndef FMN_MT
    fflush(stdout);
#else
    fmn_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
    fprintf(stderr, "the synchronous extern task %s called %s: a synchronous extern runs inside a step of the scheduler and must not"
            " send to a port or start the program (FFI-D7); complete an asynchronous extern task instead\n", fmn_ffi_in_extern, entry);
    exit(1);
  }
#ifndef FMN_MT
#else
  fmn_ffi_worker_check(entry);
#endif
}

/* a shim of an extern task whose error type is Never returned a failure */
static FMN_UNUSED void fmn_ffi_task_never(const char *sym) {
#ifndef FMN_MT
  fflush(stdout);
#else
  fmn_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
  fprintf(stderr, "the extern task %s failed, but its error type is Never: its shim must return 0\n", sym);
  exit(1);
}

/* a shim returned a String value or error without setting it (build it with fmn_ffi_string) */
static FMN_UNUSED void fmn_ffi_task_novalue(const char *sym) {
#ifndef FMN_MT
  fflush(stdout);
#else
  fmn_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
  fprintf(stderr, "the extern task %s returned without setting its String result (build it with fmn_ffi_string)\n", sym);
  exit(1);
}
