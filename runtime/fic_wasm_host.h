/* fic_wasm_host.h -- W2b (docs/WASM-DESIGN.md section 1, "Asynchronous bindings" and "Re-entrancy"): the bindings that the host
 * answers, in the WASM reactor. WasmReactor appends this text to runtime/fic_wasm_reactor.c (it uses that file's statics).
 *
 * A host binding (FIC_BIND_HOST, runtime/fic_host_task.h: a kind and a request, both Strings) parks its process as Process.sleep does:
 * fic_wasm_bind_async (every call of fic_sched_bind_async, see the reactor's renames) takes a slot of the token table, keeps a count of
 * the process there, marks the process (timer = FIC_WH_PARKED, >= 0, so kill (T1-D5) and Concurrent's cancels come back here with
 * NULL) and calls the import host_start(kind, kind length, request, request length, token). The host answers later through the export
 * fic_wasm_complete(token, ok, p, n): ok = 1 resumes the process with the n bytes at p as the result (a String), ok = 0 fails the task
 * with them as its error. Kill drops the slot and calls the import host_cancel(token).
 * A token is (generation << 16) | slot, always > 0; a slot's generation moves on every time the slot is freed, so a stale answer (to a
 * cancelled or already answered binding, or to an older use of a reused slot) does not match: it is ignored and counted
 * (fic_wasm_host_ignored), never a crash, and the result is the next delay as for a good answer. -2 is only a real failure: complete
 * before start, or from inside a drain (FIC_E_INVALID: a host that answers synchronously, from inside host_start or a subscriber; the
 * shim always answers from a later task, so it never does this).
 * fic_wasm_stop ends the program as the native loop's end does: the pending bindings are cancelled (host_cancel), the timers dropped,
 * and fic_main's own teardown runs (FIC_STATS and FIC_DROP_ALL report there); the instance is finished afterwards.
 */
#ifdef FIC_SCHED_H
#ifndef FIC_BIND_HOST
#  define FIC_BIND_HOST 64u                 /* runtime/fic_host_task.h (emitted only by a program that makes a host binding) */
#endif
#define FIC_WH_PARKED 2                      /* fic_proc.timer of a process parked on the host */

/* a binding starts: the kind and the request (UTF-8, valid for the call only) and its token */
FIC_WASM_IMPORT("host_start") void fic_host_start(const char *kind, size_t klen, const char *req, size_t rlen, int32_t token);
/* a pending binding was cancelled (its process was killed, or the program stops): a later answer to the token is ignored */
FIC_WASM_IMPORT("host_cancel") void fic_host_cancel(int32_t token);
#ifdef FIC_BIND_HTTP
/* WEB-http: an Http request starts (runtime/fic_http.h: its bytes, valid for the call only); cancelled through host_cancel */
FIC_WASM_IMPORT("http_start") void fic_http_start(const char *req, size_t n, int32_t token);
#endif

typedef struct { fic_ref proc; uint16_t gen; uint8_t live; } fic_wh_slot;
static fic_wh_slot *fic_wh;
static size_t fic_wh_len, fic_wh_cap;
static uint32_t fic_wh_n_started, fic_wh_n_completed, fic_wh_n_cancelled, fic_wh_n_ignored;

static int32_t fic_wh_token(size_t i) { return (int32_t)(((uint32_t)fic_wh[i].gen << 16) | (uint32_t)i); }

/* frees slot i (its count of the process goes to the caller) and moves its generation on (1..32767, so a token stays positive) */
static fic_ref fic_wh_release(size_t i) {
  fic_ref p = fic_wh[i].proc;
  fic_wh[i].proc = NULL; fic_wh[i].live = 0;
  fic_wh[i].gen = (uint16_t)(fic_wh[i].gen % 32767u + 1u);
  ((fic_proc *)p)->timer = -1;
  return p;
}

#ifdef FIC_BIND_HTTP
/* WEB-http: is slot i (live) an Http request? (its process is parked on the binding) */
static int fic_wh_http(size_t i) {
  fic_proc *p = (fic_proc *)fic_wh[i].proc;
  return p->root != FIC_NONE && p->root->tag == FIC_TAG_TASK_BIND && ((fic_task_bind *)p->root)->kind == FIC_BIND_HTTP;
}
#endif

#ifdef FIC_FILE_H
/* WEB-file (runtime/fic_wasm_file.h): is slot i (live) a File read or selection? */
static int fic_wh_file(size_t i) {
  fic_proc *p = (fic_proc *)fic_wh[i].proc;
  return p->root != FIC_NONE && p->root->tag == FIC_TAG_TASK_BIND
         && (((fic_task_bind *)p->root)->kind == FIC_BIND_FILE_READ || ((fic_task_bind *)p->root)->kind == FIC_BIND_FILE_SELECT);
}
static void fic_wf_start(fic_task_bind *b, int32_t token);
static void fic_wf_download(fic_task_bind *b);
static void fic_wf_clear(void);
#endif

static void fic_wh_cancel_slot(size_t i) {
  int32_t tok = fic_wh_token(i);
  fic_ref p = fic_wh_release(i);
  fic_wh_n_cancelled++;
  FIC_RC_DROP(p);
  fic_host_cancel(tok);
}

static void fic_wasm_bind_async(void *pv, void *bv) {
  fic_proc *p = (fic_proc *)pv;
  fic_task_bind *b = (fic_task_bind *)bv;
  size_t i;
  if (b == NULL) {                                                 /* a cancel: the host's, or a timer's */
    if (p->timer == FIC_WH_PARKED)
      for (i = 0; i < fic_wh_len; i++) if (fic_wh[i].live && fic_wh[i].proc == &p->h) { fic_wh_cancel_slot(i); return; }
    fic_sched_bind_async_native(p, NULL);
    return;
  }
#ifdef FIC_FILE_H
  if (b->kind == FIC_BIND_FILE_DOWNLOAD) { fic_wf_download(b); return; }         /* WEB-file: at once, never answered */
#endif
  if (b->kind != FIC_BIND_HOST
#ifdef FIC_BIND_HTTP
      && b->kind != FIC_BIND_HTTP                                  /* WEB-http: same table */
#endif
#ifdef FIC_FILE_H
      && b->kind != FIC_BIND_FILE_READ && b->kind != FIC_BIND_FILE_SELECT          /* WEB-file: same table */
#endif
     ) { fic_sched_bind_async_native(p, b); return; }
  for (i = 0; i < fic_wh_len && fic_wh[i].live; i++) {}            /* the lowest free slot */
  if (i == fic_wh_len) {
    if (fic_wh_len == fic_wh_cap) {
      size_t cap = fic_wh_cap == 0 ? 16 : fic_wh_cap * 2;
      fic_wh_slot *t;
      if (cap > 65536) { fprintf(stderr, "fic_wasm_host: more than 65536 host bindings in flight\n"); abort(); }
      t = (fic_wh_slot *)realloc(fic_wh, cap * sizeof(fic_wh_slot));
      if (t == NULL) abort();
      fic_wh = t; fic_wh_cap = cap;
    }
    fic_wh[fic_wh_len].gen = 1; fic_wh[fic_wh_len].live = 0; fic_wh[fic_wh_len].proc = NULL;
    fic_wh_len++;
  }
  FIC_RC_DUP(&p->h);
  fic_wh[i].proc = &p->h; fic_wh[i].live = 1;
  p->timer = FIC_WH_PARKED;
  fic_wh_n_started++;
#ifdef FIC_BIND_HTTP
  if (b->kind == FIC_BIND_HTTP) {                                  /* WEB-http (runtime/fic_wasm_http.h): the request is one Bytes */
    fic_http_start((const char *)FIC_VEC(b->b.p)->data, (size_t)FIC_VEC(b->b.p)->len, fic_wh_token(i));
    return;
  }
#endif
#ifdef FIC_FILE_H
  if (b->kind == FIC_BIND_FILE_READ || b->kind == FIC_BIND_FILE_SELECT) { fic_wf_start(b, fic_wh_token(i)); return; }   /* WEB-file */
#endif
  fic_host_start(FIC_STR(b->a.p)->data, (size_t)FIC_STR(b->a.p)->len, FIC_STR(b->b.p)->data, (size_t)FIC_STR(b->b.p)->len, fic_wh_token(i));
}
#endif

/* the answers that were ignored (unknown, cancelled or already answered tokens) */
FIC_WASM_EXPORT("fic_wasm_host_ignored") int fic_wasm_host_ignored(void) {
#ifdef FIC_SCHED_H
  return (int)fic_wh_n_ignored;
#else
  return 0;
#endif
}

/* the host's answer to the binding `token`: ok = 1 the result, ok = 0 the error, both the String of the n bytes at p */
FIC_WASM_EXPORT("fic_wasm_complete") double fic_wasm_complete(int32_t token, int ok, const char *p, size_t n) {
#ifdef FIC_SCHED_H
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  fic_ref proc, s;
  if (!fic_wasm_started || fic_wasm_stopping) return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_complete: the program is not running");
  if (fic_wasm_depth != 0 || fic_sched_working)
    return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_complete: called inside a drain (a host answers from a later task, never synchronously)");
  if (token <= 0 || i >= fic_wh_len || !fic_wh[i].live || fic_wh[i].gen != (uint16_t)((uint32_t)token >> 16)
#ifdef FIC_BIND_HTTP
      || fic_wh_http(i)                                            /* WEB-http: answered by fic_wasm_http_done only */
#endif
#ifdef FIC_FILE_H
      || fic_wh_file(i)                                            /* WEB-file: answered by fic_wasm_file_done only */
#endif
     ) {
    fic_wh_n_ignored++;
    return fic_wasm_next();
  }
  proc = fic_wh_release(i);
  fic_wh_n_completed++;
  s = fic_str_new(p, (int64_t)n);
  fic_wasm_depth++;
  if (((fic_proc *)proc)->root != FIC_NONE && ((fic_proc *)proc)->root->tag == FIC_TAG_TASK_BIND)
    fic_sched_resume((fic_proc *)proc, ok ? fic_task_succeed(fic_w_p(s), 1) : fic_task_fail(fic_w_p(s), 1));
  else FIC_RC_DROP(s);
  FIC_RC_DROP(proc);
  fic_wasm_depth--;
  fflush(stdout);
  return fic_wasm_next();
#else
  (void)token; (void)ok; (void)p; (void)n;
  return fic_wasm_fail(FIC_E_INVALID, "fic_wasm_complete: the program has no host bindings");
#endif
}

/* ends the program: cancels the pending host bindings, drops the timers, runs fic_main's teardown; 0, or fic_main's status
   (3: FIC_DROP_ALL or FIC_STATS found objects alive), or FIC_E_INVALID from inside a call or before start */
FIC_WASM_EXPORT("fic_wasm_stop") int fic_wasm_stop(void) {
  int rc = 0;
  if (!fic_wasm_started || fic_wasm_stopping || fic_wasm_depth != 0) return FIC_E_INVALID;
#if FIC_WASM_LOOP && defined(FIC_SCHED_H)
  {
    size_t i;
    fic_wasm_depth++;
    for (i = 0; i < fic_wh_len; i++) if (fic_wh[i].live) fic_wh_cancel_slot(i);
    while (fic_tm_len != 0) { fic_timer t = fic_tm_pop_at(0); FIC_RC_DROP(t.proc); if (t.task != NULL) FIC_RC_DROP(t.task); }
#  ifdef FIC_FILE_H
    fic_wf_clear();                                                /* WEB-file: the Files the program still has */
#  endif
#  ifdef FIC_STATS
    fprintf(stderr, "FIC_STATS host: started %u completed %u cancelled %u ignored %u\n",
            (unsigned)fic_wh_n_started, (unsigned)fic_wh_n_completed, (unsigned)fic_wh_n_cancelled, (unsigned)fic_wh_n_ignored);
#  endif
    fic_wasm_stopping = 1;
    rc = fic_main();
    fic_wasm_depth--;
    free(fic_wh); fic_wh = NULL; fic_wh_len = fic_wh_cap = 0;
  }
#elif FIC_WASM_LOOP                          /* DOM-c: a browser program without effects parks in an empty loop: its teardown */
  fic_wasm_depth++;
  fic_wasm_stopping = 1;
  rc = fic_main();
  fic_wasm_depth--;
#else
  fic_wasm_stopping = 1;
#endif
  fflush(stdout); fflush(stderr);
  return rc;
}
