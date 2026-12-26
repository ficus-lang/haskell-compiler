/* fmn_http.h -- WEB-http: the binding of elm/http on the WASM reactor (Firmiana.Mono.WebHttp, core-packages/elm/http/Http.elm).
 *
 * In a build to C, elm/http 2.x is the core package core-packages/elm/http/Http.elm: Elm's Http with Expect, Body and Part as Elm types
 * and one kernel, `Http.fmnSend progress request : Task x Bytes`. The request is one Bytes value (Http.elm fmnEncodeRequest: the JSON of
 * method, url, headers, timeout, credentials, response type, tracking and body, then the binary segments of the body); the result is
 * the raw response (Http.elm fmnResponse reads it: BadUrl_, Timeout_, NetworkError_, or the status, url, status text, headers and
 * body). `progress` is called with a progress event's text ("S sent size" or "R received size computable") and gives the task that
 * the runtime spawns, as Elm's _Http_track rawSpawns sendToSelf.
 * The binding parks its process in W2b's token table (runtime/fmn_wasm_host.h: the slot, the generation, kill and fmn_wasm_stop free
 * it and call host_cancel); runtime/fmn_wasm_http.h starts it through the import http_start and answers it from the exports
 * fmn_wasm_http_done and fmn_wasm_http_progress. Native C refuses elm/http at compile time (WebHttp.nativeRefusal; NATIVE-http, with
 * libcurl, is a later slice). Emitted after fmn_sched.h only by a program that calls the kernel.
 */
#define FMN_BIND_HTTP 65u
/* fmnSend progress request : Task x Bytes (both consumed: stored in the binding) */
static FMN_UNUSED fmn_ref fmn_http_send(fmn_ref progress, fmn_ref req) {
  return fmn_task_bind_new(FMN_BIND_HTTP, fmn_w_p(progress), fmn_w_p(req), 2, 0);
}
/* a Bytes value (elm/bytes: a raw vector of element size 1) of the n bytes at p */
static FMN_UNUSED fmn_ref fmn_http_bytes(const void *p, size_t n) {
  fmn_ref v = fmn_vec_new(n < 1 ? 1 : (int64_t)n, 1, FMN_TAG_VEC_RAW);
  FMN_VEC(v)->len = (int64_t)n;
  if (n != 0) memcpy(FMN_VEC(v)->data, p, n);
  return v;
}
