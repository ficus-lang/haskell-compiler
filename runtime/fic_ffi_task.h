/* fic_ffi_task.h: the support of synchronous `extern task` declarations (Ficus FFI-e1, docs/FFI-DESIGN.md FFI-D6, FFI-D7).

   The compiler writes one helper per extern task (Ficus.Mono.ExternTask): it keeps the arguments in a closure and runs the shim as a
   step of the process. This file is emitted after the scheduler in every program that has an extern task.

   FFI-D7: a synchronous extern runs inside a step of the scheduler, so it must not call fic_port_send or fic_port_send_json (a nested update would replace the model under a running task). Debug builds (NDEBUG not defined) keep the symbol of
   the running extern in fic_ffi_in_extern, and those entries (runtime/fic_ffi_task_ports.h) end the program with a message when it is
   set. Release builds (-DNDEBUG) do not check. A runtime entry added later (IO's loop, E3's thread safe post) calls fic_ffi_reentry. */

#ifndef FIC_MT
static const char *fic_ffi_in_extern;   /* the C symbol of the synchronous extern that runs now (debug builds), else NULL */
#else
static FIC_TLS const char *fic_ffi_in_extern;   /* the same, per thread: a worker runs the synchronous externs of its domains (T1c-3) */
#endif

#ifndef NDEBUG
#define FIC_FFI_ENTER(sym) (fic_ffi_in_extern = (sym))
#define FIC_FFI_LEAVE() (fic_ffi_in_extern = NULL)
#else
#define FIC_FFI_ENTER(sym) ((void)(sym))
#define FIC_FFI_LEAVE() ((void)0)
#endif

#ifndef FIC_MT
#else
/* T1c-3 review RN1: the host entries (fic_port_send, fic_port_send_json, fic_ffi_on_cancel) change state of the loop thread: debug builds
   refuse them on a worker, also from a pure extern, which sets no mark. The value builders are right there (the worker's own pool) */
static FIC_UNUSED void fic_ffi_worker_check(const char *entry) {
#ifndef NDEBUG
  if (fic_mt_self != 0) {
    fic_mt_crash_flush();
    fprintf(stderr, "%s was called on a worker thread, by an extern that a Concurrent process runs: only the thread that runs the program's"
            " update may call it; complete an asynchronous extern task or post work with fic_post instead (FFI-D7)\n", entry);
    exit(1);
  }
#else
  (void)entry;
#endif
}

#endif
static FIC_UNUSED void fic_ffi_reentry(const char *entry) {
  if (fic_ffi_in_extern != NULL) {
#ifndef FIC_MT
    fflush(stdout);
#else
    fic_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
    fprintf(stderr, "the synchronous extern task %s called %s: a synchronous extern runs inside a step of the scheduler and must not"
            " send to a port or start the program (FFI-D7); complete an asynchronous extern task instead\n", fic_ffi_in_extern, entry);
    exit(1);
  }
#ifndef FIC_MT
#else
  fic_ffi_worker_check(entry);
#endif
}

/* a shim of an extern task whose error type is Never returned a failure */
static FIC_UNUSED void fic_ffi_task_never(const char *sym) {
#ifndef FIC_MT
  fflush(stdout);
#else
  fic_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
  fprintf(stderr, "the extern task %s failed, but its error type is Never: its shim must return 0\n", sym);
  exit(1);
}

/* a shim returned a String value or error without setting it (build it with fic_ffi_string) */
static FIC_UNUSED void fic_ffi_task_novalue(const char *sym) {
#ifndef FIC_MT
  fflush(stdout);
#else
  fic_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
  fprintf(stderr, "the extern task %s returned without setting its String result (build it with fic_ffi_string)\n", sym);
  exit(1);
}
