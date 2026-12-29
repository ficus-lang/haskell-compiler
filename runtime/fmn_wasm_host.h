/* fmn_wasm_host.h -- W2b (docs/WASM-DESIGN.md section 1, "Asynchronous bindings" and "Re-entrancy"): the bindings that the host
 * answers, in the WASM reactor. WasmReactor appends this text to runtime/fmn_wasm_reactor.c (it uses that file's statics).
 *
 * A host binding (FMN_BIND_HOST, runtime/fmn_host_task.h: a kind and a request, both Strings) parks its process as Process.sleep does:
 * fmn_wasm_bind_async (every call of fmn_sched_bind_async, see the reactor's renames) takes a slot of the token table, keeps a count of
 * the process there, marks the process (timer = FMN_WH_PARKED, >= 0, so kill (T1-D5) and Concurrent's cancels come back here with
 * NULL) and calls the import host_start(kind, kind length, request, request length, token). The host answers later through the export
 * fmn_wasm_complete(token, ok, p, n): ok = 1 resumes the process with the n bytes at p as the result (a String), ok = 0 fails the task
 * with them as its error. Kill drops the slot and calls the import host_cancel(token).
 * A token is (generation << 16) | slot, always > 0; a slot's generation moves on every time the slot is freed, so a stale answer (to a
 * cancelled or already answered binding, or to an older use of a reused slot) does not match: it is ignored and counted
 * (fmn_wasm_host_ignored), never a crash, and the result is the next delay as for a good answer. -2 is only a real failure: complete
 * before start, or from inside a drain (FMN_E_INVALID: a host that answers synchronously, from inside host_start or a subscriber; the
 * shim always answers from a later task, so it never does this).
 * fmn_wasm_stop ends the program as the native loop's end does: the pending bindings are cancelled (host_cancel), the timers dropped,
 * and fmn_main's own teardown runs (FMN_STATS and FMN_DROP_ALL report there); the instance is finished afterwards.
 */
#ifdef FMN_SCHED_H
#ifndef FMN_BIND_HOST
#  define FMN_BIND_HOST 64u                 /* runtime/fmn_host_task.h (emitted only by a program that makes a host binding) */
#endif
#define FMN_WH_PARKED 2                      /* fmn_proc.timer of a process parked on the host */

/* a binding starts: the kind and the request (UTF-8, valid for the call only) and its token */
FMN_WASM_IMPORT("host_start") void fmn_host_start(const char *kind, size_t klen, const char *req, size_t rlen, int32_t token);
/* a pending binding was cancelled (its process was killed, or the program stops): a later answer to the token is ignored */
FMN_WASM_IMPORT("host_cancel") void fmn_host_cancel(int32_t token);
#ifdef FMN_BIND_HTTP
/* WEB-http: an Http request starts (runtime/fmn_http.h: its bytes, valid for the call only); cancelled through host_cancel */
FMN_WASM_IMPORT("http_start") void fmn_http_start(const char *req, size_t n, int32_t token);
#endif

typedef struct { fmn_ref proc; uint16_t gen; uint8_t live; } fmn_wh_slot;
static fmn_wh_slot *fmn_wh;
static size_t fmn_wh_len, fmn_wh_cap;
static FMN_UNUSED uint32_t fmn_wh_n_started, fmn_wh_n_completed, fmn_wh_n_cancelled, fmn_wh_n_ignored;

static int32_t fmn_wh_token(size_t i) { return (int32_t)(((uint32_t)fmn_wh[i].gen << 16) | (uint32_t)i); }

/* frees slot i (its count of the process goes to the caller) and moves its generation on (1..32767, so a token stays positive) */
static fmn_ref fmn_wh_release(size_t i) {
  fmn_ref p = fmn_wh[i].proc;
  fmn_wh[i].proc = NULL; fmn_wh[i].live = 0;
  fmn_wh[i].gen = (uint16_t)(fmn_wh[i].gen % 32767u + 1u);
  ((fmn_proc *)p)->timer = -1;
  return p;
}

#ifdef FMN_BIND_HTTP
/* WEB-http: is slot i (live) an Http request? (its process is parked on the binding) */
static int fmn_wh_http(size_t i) {
  fmn_proc *p = (fmn_proc *)fmn_wh[i].proc;
  return p->root != FMN_NONE && p->root->tag == FMN_TAG_TASK_BIND && ((fmn_task_bind *)p->root)->kind == FMN_BIND_HTTP;
}
#endif

#ifdef FMN_FILE_H
/* WEB-file (runtime/fmn_wasm_file.h): is slot i (live) a File read or selection? */
static int fmn_wh_file(size_t i) {
  fmn_proc *p = (fmn_proc *)fmn_wh[i].proc;
  return p->root != FMN_NONE && p->root->tag == FMN_TAG_TASK_BIND
         && (((fmn_task_bind *)p->root)->kind == FMN_BIND_FILE_READ || ((fmn_task_bind *)p->root)->kind == FMN_BIND_FILE_SELECT);
}
static void fmn_wf_start(fmn_task_bind *b, int32_t token);
static void fmn_wf_download(fmn_task_bind *b);
static void fmn_wf_clear(void);
#endif

static void fmn_wh_cancel_slot(size_t i) {
  int32_t tok = fmn_wh_token(i);
  fmn_ref p = fmn_wh_release(i);
  fmn_wh_n_cancelled++;
  FMN_RC_DROP(p);
  fmn_host_cancel(tok);
}

static void fmn_wasm_bind_async(void *pv, void *bv) {
  fmn_proc *p = (fmn_proc *)pv;
  fmn_task_bind *b = (fmn_task_bind *)bv;
  size_t i;
  if (b == NULL) {                                                 /* a cancel: the host's, or a timer's */
    if (p->timer == FMN_WH_PARKED)
      for (i = 0; i < fmn_wh_len; i++) if (fmn_wh[i].live && fmn_wh[i].proc == &p->h) { fmn_wh_cancel_slot(i); return; }
    fmn_sched_bind_async_native(p, NULL);
    return;
  }
#ifdef FMN_FILE_H
  if (b->kind == FMN_BIND_FILE_DOWNLOAD) { fmn_wf_download(b); return; }         /* WEB-file: at once, never answered */
#endif
  if (b->kind != FMN_BIND_HOST
#ifdef FMN_BIND_HTTP
      && b->kind != FMN_BIND_HTTP                                  /* WEB-http: same table */
#endif
#ifdef FMN_FILE_H
      && b->kind != FMN_BIND_FILE_READ && b->kind != FMN_BIND_FILE_SELECT          /* WEB-file: same table */
#endif
     ) { fmn_sched_bind_async_native(p, b); return; }
  for (i = 0; i < fmn_wh_len && fmn_wh[i].live; i++) {}            /* the lowest free slot */
  if (i == fmn_wh_len) {
    if (fmn_wh_len == fmn_wh_cap) {
      size_t cap = fmn_wh_cap == 0 ? 16 : fmn_wh_cap * 2;
      fmn_wh_slot *t;
      if (cap > 65536) { fprintf(stderr, "fmn_wasm_host: more than 65536 host bindings in flight\n"); abort(); }
      t = (fmn_wh_slot *)realloc(fmn_wh, cap * sizeof(fmn_wh_slot));
      if (t == NULL) abort();
      fmn_wh = t; fmn_wh_cap = cap;
    }
    fmn_wh[fmn_wh_len].gen = 1; fmn_wh[fmn_wh_len].live = 0; fmn_wh[fmn_wh_len].proc = NULL;
    fmn_wh_len++;
  }
  FMN_RC_DUP(&p->h);
  fmn_wh[i].proc = &p->h; fmn_wh[i].live = 1;
  p->timer = FMN_WH_PARKED;
  fmn_wh_n_started++;
#ifdef FMN_BIND_HTTP
  if (b->kind == FMN_BIND_HTTP) {                                  /* WEB-http (runtime/fmn_wasm_http.h): the request is one Bytes */
    fmn_http_start((const char *)FMN_VEC(b->b.p)->data, (size_t)FMN_VEC(b->b.p)->len, fmn_wh_token(i));
    return;
  }
#endif
#ifdef FMN_FILE_H
  if (b->kind == FMN_BIND_FILE_READ || b->kind == FMN_BIND_FILE_SELECT) { fmn_wf_start(b, fmn_wh_token(i)); return; }   /* WEB-file */
#endif
  fmn_host_start(FMN_STR(b->a.p)->data, (size_t)FMN_STR(b->a.p)->len, FMN_STR(b->b.p)->data, (size_t)FMN_STR(b->b.p)->len, fmn_wh_token(i));
}
#endif

/* the answers that were ignored (unknown, cancelled or already answered tokens) */
FMN_WASM_EXPORT("fmn_wasm_host_ignored") int fmn_wasm_host_ignored(void) {
#ifdef FMN_SCHED_H
  return (int)fmn_wh_n_ignored;
#else
  return 0;
#endif
}

/* the host's answer to the binding `token`: ok = 1 the result, ok = 0 the error, both the String of the n bytes at p */
FMN_WASM_EXPORT("fmn_wasm_complete") double fmn_wasm_complete(int32_t token, int ok, const char *p, size_t n) {
#ifdef FMN_SCHED_H
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  fmn_ref proc, s;
  if (!fmn_wasm_started || fmn_wasm_stopping) return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_complete: the program is not running");
  if (fmn_wasm_depth != 0 || fmn_sched_working)
    return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_complete: called inside a drain (a host answers from a later task, never synchronously)");
  if (token <= 0 || i >= fmn_wh_len || !fmn_wh[i].live || fmn_wh[i].gen != (uint16_t)((uint32_t)token >> 16)
#ifdef FMN_BIND_HTTP
      || fmn_wh_http(i)                                            /* WEB-http: answered by fmn_wasm_http_done only */
#endif
#ifdef FMN_FILE_H
      || fmn_wh_file(i)                                            /* WEB-file: answered by fmn_wasm_file_done only */
#endif
     ) {
    fmn_wh_n_ignored++;
    return fmn_wasm_next();
  }
  proc = fmn_wh_release(i);
  fmn_wh_n_completed++;
  s = fmn_str_new(p, (int64_t)n);
  fmn_wasm_depth++;
  if (((fmn_proc *)proc)->root != FMN_NONE && ((fmn_proc *)proc)->root->tag == FMN_TAG_TASK_BIND)
    fmn_sched_resume((fmn_proc *)proc, ok ? fmn_task_succeed(fmn_w_p(s), 1) : fmn_task_fail(fmn_w_p(s), 1));
  else FMN_RC_DROP(s);
  FMN_RC_DROP(proc);
  fmn_wasm_depth--;
  fflush(stdout);
  return fmn_wasm_next();
#else
  (void)token; (void)ok; (void)p; (void)n;
  return fmn_wasm_fail(FMN_E_INVALID, "fmn_wasm_complete: the program has no host bindings");
#endif
}

/* ends the program: cancels the pending host bindings, drops the timers, runs fmn_main's teardown; 0, or fmn_main's status
   (3: FMN_DROP_ALL or FMN_STATS found objects alive), or FMN_E_INVALID from inside a call or before start */
FMN_WASM_EXPORT("fmn_wasm_stop") int fmn_wasm_stop(void) {
  int rc = 0;
  if (!fmn_wasm_started || fmn_wasm_stopping || fmn_wasm_depth != 0) return FMN_E_INVALID;
#if FMN_WASM_LOOP && defined(FMN_SCHED_H)
  {
    size_t i;
    fmn_wasm_depth++;
    for (i = 0; i < fmn_wh_len; i++) if (fmn_wh[i].live) fmn_wh_cancel_slot(i);
    while (fmn_tm_len != 0) { fmn_timer t = fmn_tm_pop_at(0); FMN_RC_DROP(t.proc); if (t.task != NULL) FMN_RC_DROP(t.task); }
#  ifdef FMN_FILE_H
    fmn_wf_clear();                                                /* WEB-file: the Files the program still has */
#  endif
#  ifdef FMN_STATS
    fprintf(stderr, "FMN_STATS host: started %u completed %u cancelled %u ignored %u\n",
            (unsigned)fmn_wh_n_started, (unsigned)fmn_wh_n_completed, (unsigned)fmn_wh_n_cancelled, (unsigned)fmn_wh_n_ignored);
#  endif
    fmn_wasm_stopping = 1;
    rc = fmn_main();
    fmn_wasm_depth--;
    free(fmn_wh); fmn_wh = NULL; fmn_wh_len = fmn_wh_cap = 0;
  }
#elif FMN_WASM_LOOP                          /* DOM-c: a browser program without effects parks in an empty loop: its teardown */
  fmn_wasm_depth++;
  fmn_wasm_stopping = 1;
  rc = fmn_main();
  fmn_wasm_depth--;
#else
  fmn_wasm_stopping = 1;
#endif
  fflush(stdout); fflush(stderr);
  return rc;
}
