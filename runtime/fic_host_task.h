/* fic_host_task.h -- W2b (docs/WASM-DESIGN.md section 1, "Asynchronous bindings"): the binding that the host answers.
 *
 * A host binding is a task binding of kind FIC_BIND_HOST holding two Strings: the kind (which host handler answers it) and the request.
 * The process that runs it parks, as Process.sleep does, until the host answers: in the WASM reactor, runtime/fic_wasm_host.h starts
 * the request through the import fic_host_start and resumes the process from the export fic_wasm_complete (Ok: a String, Err: a
 * String). Native C has no host yet (IO-D10's poll loop is a later slice): running one there stops with "internal: a binding of kind 64".
 * Emitted after fic_sched.h only by a program that calls the kernel (Ficus.Mono.WasmHost); today only the test-only module
 * `FicusWasmHostTest` reaches it (ficus-tests/wasmports/host), no public API does.
 */
#define FIC_BIND_HOST 64u
/* hostTask kind request : Task String String (both consumed) */
static FIC_UNUSED fic_ref fic_host_task(fic_ref kind, fic_ref req) {
  return fic_task_bind_new(FIC_BIND_HOST, fic_w_p(kind), fic_w_p(req), 2, 0);
}
