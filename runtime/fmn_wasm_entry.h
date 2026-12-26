/* fmn_wasm_entry.h -- R2 #5: the common prologue of the DOM exports (runtime/fmn_browser.h, fmn_vdom_event.h, fmn_vdom_diff.h), as
 * fmn_wasm_send, fmn_wasm_tick and fmn_wasm_complete have it: the program has started and is not stopping, and the call counts in
 * fmn_wasm_depth while it runs (so fmn_wasm_tick from a port subscriber inside it is refused, and the budget of WASM-yield and the
 * -3 of fmn_wasm_next belong to the outermost call only). Appended to the reactor unit after fmn_wasm_reactor.c (WasmReactor); the
 * program's C sees the prototypes that fmn_wasm_reactor.c declares before it includes the program. */

/* 1: the export may run (fmn_wasm_leave when it is done); 0: refused, with FMN_E_INVALID and the text `what` (fmn_wasm_error) */
static __attribute__((unused)) int fmn_wasm_enter(const char *what) {
  if (!fmn_wasm_started || fmn_wasm_stopping) { fmn_wasm_fail(FMN_E_INVALID, what); return 0; }
  fmn_wasm_depth++;
  return 1;
}
static __attribute__((unused)) void fmn_wasm_leave(void) { fmn_wasm_depth--; }
/* the check alone, for an export that runs no program code (fmn_wasm_event_release) */
static __attribute__((unused)) int fmn_wasm_running(void) { return fmn_wasm_started && !fmn_wasm_stopping; }
