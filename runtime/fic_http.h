/* fic_http.h -- WEB-http: the binding of elm/http on the WASM reactor (Ficus.Mono.WebHttp, core-packages/elm/http/Http.elm).
 *
 * In a build to C, elm/http 2.x is the core package core-packages/elm/http/Http.elm: Elm's Http with Expect, Body and Part as Elm types
 * and one kernel, `Http.ficSend progress request : Task x Bytes`. The request is one Bytes value (Http.elm ficEncodeRequest: the JSON of
 * method, url, headers, timeout, credentials, response type, tracking and body, then the binary segments of the body); the result is
 * the raw response (Http.elm ficResponse reads it: BadUrl_, Timeout_, NetworkError_, or the status, url, status text, headers and
 * body). `progress` is called with a progress event's text ("S sent size" or "R received size computable") and gives the task that
 * the runtime spawns, as Elm's _Http_track rawSpawns sendToSelf.
 * The binding parks its process in W2b's token table (runtime/fic_wasm_host.h: the slot, the generation, kill and fic_wasm_stop free
 * it and call host_cancel); runtime/fic_wasm_http.h starts it through the import http_start and answers it from the exports
 * fic_wasm_http_done and fic_wasm_http_progress. Native C refuses elm/http at compile time (WebHttp.nativeRefusal; NATIVE-http, with
 * libcurl, is a later slice). Emitted after fic_sched.h only by a program that calls the kernel.
 */
#define FIC_BIND_HTTP 65u
/* ficSend progress request : Task x Bytes (both consumed: stored in the binding) */
static FIC_UNUSED fic_ref fic_http_send(fic_ref progress, fic_ref req) {
  return fic_task_bind_new(FIC_BIND_HTTP, fic_w_p(progress), fic_w_p(req), 2, 0);
}
/* a Bytes value (elm/bytes: a raw vector of element size 1) of the n bytes at p */
static FIC_UNUSED fic_ref fic_http_bytes(const void *p, size_t n) {
  fic_ref v = fic_vec_new(n < 1 ? 1 : (int64_t)n, 1, FIC_TAG_VEC_RAW);
  FIC_VEC(v)->len = (int64_t)n;
  if (n != 0) memcpy(FIC_VEC(v)->data, p, n);
  return v;
}
