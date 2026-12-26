/* fmn_host_task.h -- W2b (docs/WASM-DESIGN.md section 1, "Asynchronous bindings"): the binding that the host answers.
 *
 * A host binding is a task binding of kind FMN_BIND_HOST holding two Strings: the kind (which host handler answers it) and the request.
 * The process that runs it parks, as Process.sleep does, until the host answers: in the WASM reactor, runtime/fmn_wasm_host.h starts
 * the request through the import fmn_host_start and resumes the process from the export fmn_wasm_complete (Ok: a String, Err: a
 * String). A native .gui asks the GUI host the same way (runtime/fmn_host.h: host_start, fmn_rx_complete). A program without a host (a
 * native executable, a WASM command) fails the task with `no-host: KIND` (GUI-R3a, fmn_host_absent: Firmiana.Mono.HostApi.patchSched).
 * Emitted after fmn_sched.h only by a program that calls the kernel (Firmiana.Mono.WasmHost): Firmiana.Host.call, and hostTask of the
 * test-only module `FirmianaWasmHostTest` (firmiana-tests/wasmports/host).
 */
#define FMN_BIND_HOST 64u
/* hostTask kind request : Task String String (both consumed) */
static FMN_UNUSED fmn_ref fmn_host_task(fmn_ref kind, fmn_ref req) {
  return fmn_task_bind_new(FMN_BIND_HOST, fmn_w_p(kind), fmn_w_p(req), 2, 0);
}
/* GUI-R3a: no host takes the binding b of p; the process goes on in the queue, as after Time.now */
static void fmn_host_absent(fmn_proc *p, fmn_task_bind *b) {
  fmn_ref pre = fmn_str_new("no-host: ", 9), s = fmn_str_append(pre, b->a.p);
  FMN_RC_DROP(pre);
  fmn_sched_resume(p, fmn_task_fail(fmn_w_p(s), 1));
}
