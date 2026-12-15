/* fic_host_task.h -- W2b (docs/WASM-DESIGN.md section 1, "Asynchronous bindings"): the binding that the host answers.
 *
 * A host binding is a task binding of kind FIC_BIND_HOST holding two Strings: the kind (which host handler answers it) and the request.
 * The process that runs it parks, as Process.sleep does, until the host answers: in the WASM reactor, runtime/fic_wasm_host.h starts
 * the request through the import fic_host_start and resumes the process from the export fic_wasm_complete (Ok: a String, Err: a
 * String). A native .gui asks the GUI host the same way (runtime/fic_host.h: host_start, fic_rx_complete). A program without a host (a
 * native executable, a WASM command) fails the task with `no-host: KIND` (GUI-R3a, fic_host_absent: Ficus.Mono.HostApi.patchSched).
 * Emitted after fic_sched.h only by a program that calls the kernel (Ficus.Mono.WasmHost): Ficus.Host.call, and hostTask of the
 * test-only module `FicusWasmHostTest` (ficus-tests/wasmports/host).
 */
#define FIC_BIND_HOST 64u
/* hostTask kind request : Task String String (both consumed) */
static FIC_UNUSED fic_ref fic_host_task(fic_ref kind, fic_ref req) {
  return fic_task_bind_new(FIC_BIND_HOST, fic_w_p(kind), fic_w_p(req), 2, 0);
}
/* GUI-R3a: no host takes the binding b of p; the process goes on in the queue, as after Time.now */
static void fic_host_absent(fic_proc *p, fic_task_bind *b) {
  fic_ref pre = fic_str_new("no-host: ", 9), s = fic_str_append(pre, b->a.p);
  FIC_RC_DROP(pre);
  fic_sched_resume(p, fic_task_fail(fic_w_p(s), 1));
}
