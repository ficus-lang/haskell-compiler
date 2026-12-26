/* fmn_wasm_http.h -- WEB-http: the answers to elm/http's requests in the WASM reactor (runtime/fmn_http.h; the shim's side is
 * runtime/fmn_wasm_http.js). WasmReactor appends this text after runtime/fmn_wasm_host.h, whose token table holds the request: the
 * binding FMN_BIND_HTTP takes a slot as a host binding does and calls the import http_start(request, length, token); kill and
 * fmn_wasm_stop free the slot and call host_cancel (the shim aborts the XMLHttpRequest).
 *
 * fmn_wasm_http_done(token, p, n): the request ended; the n bytes at p are the raw response (Http.elm fmnResponse), the process
 *   resumes with them as a Bytes value. As fmn_wasm_complete: refused inside a drain, a stale token is ignored and counted.
 * fmn_wasm_http_progress(token, p, n): a progress event of a tracked request (the text of Http.elm fmnProgress); the binding's
 *   progress function makes the task that is spawned, as Elm's _Http_track rawSpawns `sendToSelf router (tracker, progress)`. A stale
 *   token (the request was cancelled or has ended) is ignored, as Elm's `xhr.__isAborted` check does. Neither answer resumes anything
 *   that fmn_wasm_complete could: a String answer to an Http token is ignored (fmn_wasm_host.h).
 */
#ifdef FMN_BIND_HTTP

/* the live Http slot of `token`, or -1 */
static long fmn_wh_http_slot(int32_t token) {
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  if (token <= 0 || i >= fmn_wh_len || !fmn_wh[i].live || fmn_wh[i].gen != (uint16_t)((uint32_t)token >> 16) || !fmn_wh_http(i))
    return -1;
  return (long)i;
}

FMN_WASM_EXPORT("fmn_wasm_http_done") double fmn_wasm_http_done(int32_t token, const char *p, size_t n) {
  long i;
  fmn_ref proc;
  if (!fmn_wasm_started || fmn_wasm_stopping) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_http_done: the program is not running");
  if (fmn_wasm_depth != 0 || fmn_sched_working)
    return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_http_done: called inside a drain (the host answers from a later task)");
  i = fmn_wh_http_slot(token);
  if (i < 0) { fmn_wh_n_ignored++; return fmn_wasm_next(); }
  proc = fmn_wh_release((size_t)i);
  fmn_wh_n_completed++;
  fmn_wasm_depth++;
  fmn_sched_resume((fmn_proc *)proc, fmn_task_succeed(fmn_w_p(fmn_http_bytes(p, n)), 1));
  FMN_RC_DROP(proc);
  fmn_wasm_depth--;
  fflush(stdout);
  return fmn_wasm_next();
}

FMN_WASM_EXPORT("fmn_wasm_http_progress") double fmn_wasm_http_progress(int32_t token, const char *p, size_t n) {
  long i;
  fmn_task_bind *b;
  fmn_word task;
  if (!fmn_wasm_started || fmn_wasm_stopping) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_http_progress: the program is not running");
  if (fmn_wasm_depth != 0 || fmn_sched_working)
    return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_http_progress: called inside a drain (the host answers from a later task)");
  i = fmn_wh_http_slot(token);
  if (i < 0) { fmn_wh_n_ignored++; return fmn_wasm_next(); }
  b = (fmn_task_bind *)((fmn_proc *)fmn_wh[i].proc)->root;
  fmn_wasm_depth++;
  task = fmn_ap1(b->a.p, 1u, fmn_w_p(fmn_str_new(p, (int64_t)n)));      /* progress text : Task Never () */
  { fmn_ref q = fmn_sched_raw_spawn(task.p); FMN_RC_DROP(q); }
  fmn_wasm_depth--;
  fflush(stdout);
  return fmn_wasm_next();
}

#endif
