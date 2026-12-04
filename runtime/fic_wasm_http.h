/* fic_wasm_http.h -- WEB-http: the answers to elm/http's requests in the WASM reactor (runtime/fic_http.h; the shim's side is
 * runtime/fic_wasm_http.js). WasmReactor appends this text after runtime/fic_wasm_host.h, whose token table holds the request: the
 * binding FIC_BIND_HTTP takes a slot as a host binding does and calls the import http_start(request, length, token); kill and
 * fic_wasm_stop free the slot and call host_cancel (the shim aborts the XMLHttpRequest).
 *
 * fic_wasm_http_done(token, p, n): the request ended; the n bytes at p are the raw response (Http.elm ficResponse), the process
 *   resumes with them as a Bytes value. As fic_wasm_complete: refused inside a drain, a stale token is ignored and counted.
 * fic_wasm_http_progress(token, p, n): a progress event of a tracked request (the text of Http.elm ficProgress); the binding's
 *   progress function makes the task that is spawned, as Elm's _Http_track rawSpawns `sendToSelf router (tracker, progress)`. A stale
 *   token (the request was cancelled or has ended) is ignored, as Elm's `xhr.__isAborted` check does. Neither answer resumes anything
 *   that fic_wasm_complete could: a String answer to an Http token is ignored (fic_wasm_host.h).
 */
#ifdef FIC_BIND_HTTP

/* the live Http slot of `token`, or -1 */
static long fic_wh_http_slot(int32_t token) {
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  if (token <= 0 || i >= fic_wh_len || !fic_wh[i].live || fic_wh[i].gen != (uint16_t)((uint32_t)token >> 16) || !fic_wh_http(i))
    return -1;
  return (long)i;
}

FIC_WASM_EXPORT("fic_wasm_http_done") double fic_wasm_http_done(int32_t token, const char *p, size_t n) {
  long i;
  fic_ref proc;
  if (!fic_wasm_started || fic_wasm_stopping) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_http_done: the program is not running");
  if (fic_wasm_depth != 0 || fic_sched_working)
    return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_http_done: called inside a drain (the host answers from a later task)");
  i = fic_wh_http_slot(token);
  if (i < 0) { fic_wh_n_ignored++; return fic_wasm_next(); }
  proc = fic_wh_release((size_t)i);
  fic_wh_n_completed++;
  fic_wasm_depth++;
  fic_sched_resume((fic_proc *)proc, fic_task_succeed(fic_w_p(fic_http_bytes(p, n)), 1));
  FIC_RC_DROP(proc);
  fic_wasm_depth--;
  fflush(stdout);
  return fic_wasm_next();
}

FIC_WASM_EXPORT("fic_wasm_http_progress") double fic_wasm_http_progress(int32_t token, const char *p, size_t n) {
  long i;
  fic_task_bind *b;
  fic_word task;
  if (!fic_wasm_started || fic_wasm_stopping) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_http_progress: the program is not running");
  if (fic_wasm_depth != 0 || fic_sched_working)
    return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_http_progress: called inside a drain (the host answers from a later task)");
  i = fic_wh_http_slot(token);
  if (i < 0) { fic_wh_n_ignored++; return fic_wasm_next(); }
  b = (fic_task_bind *)((fic_proc *)fic_wh[i].proc)->root;
  fic_wasm_depth++;
  task = fic_ap1(b->a.p, 1u, fic_w_p(fic_str_new(p, (int64_t)n)));      /* progress text : Task Never () */
  { fic_ref q = fic_sched_raw_spawn(task.p); FIC_RC_DROP(q); }
  fic_wasm_depth--;
  fflush(stdout);
  return fic_wasm_next();
}

#endif
