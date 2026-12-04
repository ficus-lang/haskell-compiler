/* fic_wasm_entry.h -- R2 #5: the common prologue of the DOM exports (runtime/fic_browser.h, fic_vdom_event.h, fic_vdom_diff.h), as
 * fic_wasm_send, fic_wasm_tick and fic_wasm_complete have it: the program has started and is not stopping, and the call counts in
 * fic_wasm_depth while it runs (so fic_wasm_tick from a port subscriber inside it is refused, and the budget of WASM-yield and the
 * -3 of fic_wasm_next belong to the outermost call only). Appended to the reactor unit after fic_wasm_reactor.c (WasmReactor); the
 * program's C sees the prototypes that fic_wasm_reactor.c declares before it includes the program. */

/* 1: the export may run (fic_wasm_leave when it is done); 0: refused, with FIC_E_INVALID and the text `what` (fic_wasm_error) */
static __attribute__((unused)) int fic_wasm_enter(const char *what) {
  if (!fic_wasm_started || fic_wasm_stopping) { fic_wasm_fail(FIC_E_INVALID, what); return 0; }
  fic_wasm_depth++;
  return 1;
}
static __attribute__((unused)) void fic_wasm_leave(void) { fic_wasm_depth--; }
/* the check alone, for an export that runs no program code (fic_wasm_event_release) */
static __attribute__((unused)) int fic_wasm_running(void) { return fic_wasm_started && !fic_wasm_stopping; }
