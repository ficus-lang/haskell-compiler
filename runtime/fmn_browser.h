/* fmn_browser.h -- DOM-d (docs/DOM-DESIGN.md section 8): the kernels of elm/browser's effect modules, compiled from their Elm source
 * (Browser.Events, Browser.AnimationManager) and of overlay/FmnOverlayBrowser.elm's navigation. Emitted after the scheduler, only by a
 * browser program whose C calls fmn_bx_ (Firmiana.Mono.BrowserFx, which also patches runtime/fmn_sched.h: the kinds below start in
 * fmn_bx_start, a kill of a parked process comes to fmn_bx_cancel, the platform's teardown calls fmn_bx_teardown first).
 *
 *   Elm.Kernel.Browser.on node name sendToSelf: spawns a process whose binding (FMN_BIND_BX_ON) adds the listener and never completes
 *     (Elm's _Browser_on); the process waits in a slot of the table below. On the WASM reactor the import dom_listen adds it (node "d"
 *     the document, "w" the window, passive) and the shim's listener calls fmn_wasm_global_event with the event's snapshot (DOM-c's
 *     partial objects): `sendToSelf event` runs in a new process (Elm's rawSpawn), so Browser.Events' onSelfMsg decodes the event
 *     while it is live (R2 #2: until it has decoded it, runtime/fmn_bx_live.h). Killing the process removes the listener (dom_unlisten).
 *   decodeEvent (Browser.Events, fmn_bx_decode): fmn_jd_run with the misses (runtime/fmn_vdom_event.h); a miss on the live
 *     event asks the shim for a larger snapshot of it (the import dom_more) and decodes again, so every decoder sees what Elm's sees.
 *   Elm.Kernel.Browser.rAF (): completes with Date.now() in the next animation frame (dom_raf; the shim's callback calls fmn_wasm_raf,
 *     in the order of the requests, after the program's own frame request when a step asked for one first, as in Elm).
 *   Elm.Kernel.Browser.now (): completes at once with the time (Elm's _Browser_now: Date.now()).
 *   domCall op request (Browser.Dom, overlay): the host answers in the next animation frame, in request order as Elm's withNode and
 *     withWindow do (dom_call, fmn_wasm_dom_done): a String (JSON of the values) or a failure (the id: NotFound).
 *   navigate op url (Browser.Navigation): history.pushState (0), replaceState (1), go (2: the Int in url), location = url (3), reload
 *     (4, 5 skipping the cache), then for 0 to 2 Elm's key(): onUrlChange of the location, sent at once inside the binding. The task
 *     never completes (Task.perform never).
 * Natively there is no host: a listener and an animation frame wait until the program ends (FMN_DOM_TRACE counts them), unless
 * FMN_DOM_EVENTS replays a WASM run's trace (runtime/fmn_vdom_event.h: its G lines are events of the listener of that type and target,
 * its F lines animation frames); navigation changes the native location (runtime/fmn_vdom_diff.h). */
#define FMN_BX_TABLE_H 1

typedef struct { fmn_ref proc; uint32_t seq; uint16_t gen; uint8_t live, kind; } fmn_bx_slot;

static fmn_bx_slot *fmn_bx;
static size_t fmn_bx_len, fmn_bx_cap;
static uint32_t fmn_bx_seq;                              /* the order of the requests (Browser.Dom's answers come in it) */
static long fmn_bx_n_listen, fmn_bx_n_raf, fmn_bx_n_events, fmn_bx_n_more;

#ifdef FMN_WASM_REACTOR
__attribute__((import_module("firmiana"), import_name("dom_listen"))) void fmn_host_dom_listen(int target, const char *name, size_t n, int32_t token);
__attribute__((import_module("firmiana"), import_name("dom_unlisten"))) void fmn_host_dom_unlisten(int32_t token);
__attribute__((import_module("firmiana"), import_name("dom_raf"))) void fmn_host_dom_raf(int32_t token);
__attribute__((import_module("firmiana"), import_name("dom_raf_cancel"))) void fmn_host_dom_raf_cancel(int32_t token);
/* the live event's snapshot grown by the misses (JSON [[path..., key], ...]): its length, the bytes at *out (fmn_wasm_alloc'd: freed
   here), or -1 when nothing new could be read; id: the event's (R2 #2: runtime/fmn_bx_live.h) */
__attribute__((import_module("firmiana"), import_name("dom_more"))) int32_t fmn_host_dom_more(int32_t id, const char *miss, size_t n, char **out);
__attribute__((import_module("firmiana"), import_name("nav"))) void fmn_host_nav(int op, const char *url, size_t n);
/* Browser.Dom: "op<TAB>request", answered in the next animation frame by fmn_wasm_dom_done (a killed request's answer is ignored) */
__attribute__((import_module("firmiana"), import_name("dom_call"))) void fmn_host_dom_call(const char *p, size_t n, int32_t token);
#endif

static int32_t fmn_bx_token(size_t i) { return (int32_t)(((uint32_t)fmn_bx[i].gen << 16) | (uint32_t)i); }
static size_t fmn_bx_slot_of(int32_t token) {           /* the live slot of a token, else fmn_bx_len */
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  if (token <= 0 || i >= fmn_bx_len || !fmn_bx[i].live || fmn_bx[i].gen != (uint16_t)((uint32_t)token >> 16)) return fmn_bx_len;
  return i;
}
#ifndef FMN_WASM_REACTOR
static int fmn_bx_replay_global(const char *type, char target, const char *json);
static int fmn_bx_replay_frame(double ms);
static int fmn_bx_replay_dom(int ok, const char *text);
#endif
static size_t fmn_bx_take(fmn_proc *p, int kind) {
  size_t i;
#ifndef FMN_WASM_REACTOR
  fmn_vdev_global_fn = fmn_bx_replay_global; fmn_vdev_frame_fn = fmn_bx_replay_frame;     /* the native replay (fmn_vdom_event.h) */
  fmn_vdev_dom_fn = fmn_bx_replay_dom;
#endif
  for (i = 0; i < fmn_bx_len && fmn_bx[i].live; i++) {}
  if (i == fmn_bx_len) {
    if (fmn_bx_len == fmn_bx_cap) {
      size_t cap = fmn_bx_cap == 0 ? 16 : fmn_bx_cap * 2;
      fmn_bx_slot *t;
      if (cap > 65536) { fprintf(stderr, "fmn_browser: more than 65536 listeners and frame requests\n"); abort(); }
      t = (fmn_bx_slot *)realloc(fmn_bx, cap * sizeof(fmn_bx_slot));
      if (t == NULL) abort();
      fmn_bx = t; fmn_bx_cap = cap;
    }
    fmn_bx[fmn_bx_len].gen = 1; fmn_bx[fmn_bx_len].live = 0; fmn_bx[fmn_bx_len].proc = NULL;
    fmn_bx_len++;
  }
  FMN_RC_DUP(&p->h);
  fmn_bx[i].proc = &p->h; fmn_bx[i].live = 1; fmn_bx[i].kind = (uint8_t)kind; fmn_bx[i].seq = fmn_bx_seq++;
  p->timer = FMN_BX_PARKED;
  return i;
}
static fmn_ref fmn_bx_release(size_t i) {               /* the slot's count of the process goes to the caller */
  fmn_ref p = fmn_bx[i].proc;
  fmn_bx[i].proc = NULL; fmn_bx[i].live = 0;
  fmn_bx[i].gen = (uint16_t)(fmn_bx[i].gen % 32767u + 1u);
  ((fmn_proc *)p)->timer = -1;
  return p;
}
static void fmn_bx_unhost(size_t i) {
#ifdef FMN_WASM_REACTOR
  if (fmn_bx[i].kind == FMN_BIND_BX_ON) fmn_host_dom_unlisten(fmn_bx_token(i));
  else if (fmn_bx[i].kind == FMN_BIND_BX_RAF) fmn_host_dom_raf_cancel(fmn_bx_token(i));     /* Browser.Dom: Elm runs it anyway */
#else
  (void)i;
#endif
}

/* ---- the kernels ---- */
/* Elm.Kernel.Browser.on node name sendToSelf (node, name borrowed; f consumed): a Task of the listener's process */
static FMN_UNUSED fmn_ref fmn_bx_on(fmn_ref node, fmn_ref name, fmn_ref f) {
  fmn_string *a = FMN_STR(node), *b = FMN_STR(name);
  fmn_ref s;
  char *t = (char *)malloc((size_t)(a->len + b->len) + 1);
  if (t == NULL) abort();
  memcpy(t, a->data, (size_t)a->len); memcpy(t + a->len, b->data, (size_t)b->len);
  s = fmn_str_new(t, a->len + b->len);
  free(t);
  return fmn_task_spawn(fmn_task_bind_new(FMN_BIND_BX_ON, fmn_w_p(s), fmn_w_p(f), 2, 0));
}
static FMN_UNUSED fmn_ref fmn_bx_raf(void) { return fmn_task_bind_new(FMN_BIND_BX_RAF, FMN_W_UNIT, FMN_W_UNIT, 0, 0); }
static FMN_UNUSED fmn_ref fmn_bx_now(void) { return fmn_task_bind_new(FMN_BIND_BX_NOW, FMN_W_UNIT, FMN_W_UNIT, 0, 0); }
/* Browser.Dom (overlay domCall op req, both borrowed): a task of the host's answer (a String), or its failure (the id: NotFound) */
static FMN_UNUSED fmn_ref fmn_bx_dom(fmn_ref op, fmn_ref req) {
  fmn_string *a = FMN_STR(op), *b = FMN_STR(req);
  fmn_ref s;
  char *t = (char *)malloc((size_t)(a->len + b->len) + 2);
  if (t == NULL) abort();
  memcpy(t, a->data, (size_t)a->len); t[a->len] = '\t'; memcpy(t + a->len + 1, b->data, (size_t)b->len);
  s = fmn_str_new(t, a->len + b->len + 1);
  free(t);
  return fmn_task_bind_new(FMN_BIND_BX_DOM, fmn_w_p(s), FMN_W_UNIT, 1, 0);
}
static FMN_UNUSED fmn_ref fmn_bx_nav(int64_t op, fmn_ref url) { return fmn_task_bind_new(FMN_BIND_BX_NAV, fmn_w_p(url), FMN_W_UNIT, 1, (double)op); }

static void fmn_bx_navigate(int op, fmn_ref url) {
  fmn_string *u = FMN_STR(url);
#ifdef FMN_WASM_REACTOR
  fmn_host_nav(op, u->data, (size_t)u->len);
#else
  if (op == 0 || op == 1) fmn_browser_loc_go(u->data, (size_t)u->len);
#endif
  if (op <= 2 && fmn_browser_url_change_fn != NULL) fmn_browser_url_change_fn();     /* Elm's key() */
}

/* a binding of the kinds above starts (from fmn_sched_bind_async, patched) */
static void fmn_bx_start(void *pv, void *bv) {
  fmn_proc *p = (fmn_proc *)pv;
  fmn_task_bind *b = (fmn_task_bind *)bv;
  size_t i;
  switch (b->kind) {
  case FMN_BIND_BX_NOW: fmn_sched_resume(p, fmn_task_succeed(fmn_w_i(fmn_time_now_ms()), 0)); return;
  case FMN_BIND_BX_NAV: fmn_bx_navigate((int)b->ms, b->a.p); return;          /* never completes: the queue drops the process */
  case FMN_BIND_BX_ON:
    i = fmn_bx_take(p, FMN_BIND_BX_ON);
    fmn_bx_n_listen++;
#ifdef FMN_WASM_REACTOR
    {
      fmn_string *s = FMN_STR(b->a.p);
      fmn_host_dom_listen(s->data[0] == 'w' ? 1 : 0, s->data + 1, (size_t)s->len - 1, fmn_bx_token(i));
    }
#endif
    return;
  case FMN_BIND_BX_RAF:
    i = fmn_bx_take(p, FMN_BIND_BX_RAF);
    fmn_bx_n_raf++;
#ifdef FMN_WASM_REACTOR
    fmn_host_dom_raf(fmn_bx_token(i));
#endif
    (void)i;
    return;
  case FMN_BIND_BX_DOM:
    i = fmn_bx_take(p, FMN_BIND_BX_DOM);
#ifdef FMN_WASM_REACTOR
    fmn_host_dom_call(FMN_STR(b->a.p)->data, (size_t)FMN_STR(b->a.p)->len, fmn_bx_token(i));
#endif
    (void)i;
    return;
  default: fprintf(stderr, "internal: a binding of kind %u\n", (unsigned)b->kind); abort();
  }
}

/* a kill of a parked process (Process.kill: Browser.Events' onEffects, AnimationManager's) */
static void fmn_bx_cancel(void *pv) {
  size_t i;
  for (i = 0; i < fmn_bx_len; i++)
    if (fmn_bx[i].live && fmn_bx[i].proc == (fmn_ref)pv) {
      fmn_bx_unhost(i);
      FMN_RC_DROP(fmn_bx_release(i));
      return;
    }
  ((fmn_proc *)pv)->timer = -1;
}

/* the end of the program: the listeners and frame requests go, and so do the processes' bindings (their closures hold routers) */
static void fmn_bx_teardown(void) {
  size_t i;
  const char *t;
  for (i = 0; i < fmn_bx_len; i++)
    if (fmn_bx[i].live) {
      fmn_proc *p;
      fmn_ref root;
      fmn_bx_unhost(i);
      p = (fmn_proc *)fmn_bx_release(i);
      root = p->root; p->root = fmn_none();
      FMN_RC_DROP(root);
      FMN_RC_DROP(&p->h);
    }
  free(fmn_bx); fmn_bx = NULL; fmn_bx_len = fmn_bx_cap = 0;
  fmn_bx_live_clear();                                  /* R2 #2 */
  t = getenv("FMN_DOM_TRACE");
  if (t != NULL && t[0] == '1')
    fprintf(stderr, "dom globals: %ld listeners, %ld frame requests, %ld events, %ld snapshot extensions\n", fmn_bx_n_listen, fmn_bx_n_raf,
            fmn_bx_n_events, fmn_bx_n_more);
}

/* ---- the live events (fmn_wasm_global_event; R2 #2: one entry per event until the manager has decoded it, runtime/fmn_bx_live.h)
   and decodeEvent ---- */

/* Json.Decode.decodeValue with DOM-c's misses (dec, val borrowed): NULL and *out, or the Error (as fmn_jd_decode_value) */
static FMN_UNUSED fmn_ref fmn_bx_decode(fmn_ref dec, fmn_ref val, fmn_word *out) {
  int k = fmn_bx_live_of(val);
  int32_t id = k >= 0 ? fmn_bx_lv[k].id : 0;
  fmn_ref v = k >= 0 ? fmn_bx_lv[k].cur : val, err;
  char code = 'p';
  int round;
  FMN_RC_DUP(v);
  for (round = 0;; round++) {
    free(fmn_vdev_miss.p); fmn_sb_init(&fmn_vdev_miss); fmn_vdev_nmiss = 0;
    err = fmn_vdev_run(dec, v, out, &code);
    k = id != 0 ? fmn_bx_live_by_id(id) : -1;
    if (fmn_vdev_nmiss == 0 || k < 0 || v != fmn_bx_lv[k].cur || round >= 63) break;
#ifdef FMN_WASM_REACTOR
    {
      char *p = NULL;
      int32_t n;
      fmn_ref text, nv;
      fmn_sb_puts(&fmn_vdev_miss, "]");
      n = fmn_host_dom_more(id, fmn_vdev_miss.p, (size_t)fmn_vdev_miss.n, &p);
      if (n < 0 || p == NULL) break;
      text = fmn_str_new(p, (int64_t)n);
      free(p);
      nv = fmn_json_parse(text);
      FMN_RC_DROP(text);
      if (nv == NULL) break;
      fmn_bx_n_more++;
      if (err != NULL) FMN_RC_DROP(err); else if (code == 'p') FMN_RC_DROP(out->p);
      FMN_RC_DROP(v);
      FMN_RC_DROP(fmn_bx_lv[k].cur);
      fmn_bx_lv[k].cur = nv;
      FMN_RC_DUP(nv);
      v = nv;
    }
#else
    break;
#endif
  }
  FMN_RC_DROP(v);
  free(fmn_vdev_miss.p); fmn_sb_init(&fmn_vdev_miss); fmn_vdev_nmiss = 0;
  return err;
}

/* a listener's event (the snapshot as JSON text of n bytes; id: the shim's name of the event, 0 natively): sendToSelf event in a new
   process. R2 #2: the event stays live (an entry of runtime/fmn_bx_live.h) until the manager has decoded it, also across a budget
   stop of WASM-yield; without an entry the shim is told at once that the id is done */
static void fmn_bx_event(int32_t token, int32_t id, const char *json, size_t n) {
  size_t i = fmn_bx_slot_of(token);
  fmn_proc *p;
  fmn_ref text, ev, task, q;
  if (i == fmn_bx_len || fmn_bx[i].kind != FMN_BIND_BX_ON) goto none;
  p = (fmn_proc *)fmn_bx[i].proc;
  if (p->root == FMN_NONE || p->root->tag != FMN_TAG_TASK_BIND) goto none;
  text = fmn_str_new(json, (int64_t)n);
  ev = fmn_json_parse(text);
  FMN_RC_DROP(text);
  if (ev == NULL) goto none;
  fmn_bx_n_events++;
#ifdef FMN_WASM_REACTOR
  fmn_bx_live_add(ev, id);
#endif
  task = fmn_ap1(((fmn_task_bind *)p->root)->b.p, 1u, fmn_w_p(ev)).p;
  q = fmn_sched_raw_spawn(task);
  FMN_RC_DROP(q);
  return;
none:
#ifdef FMN_WASM_REACTOR
  fmn_host_dom_end(id);
#endif
  (void)id;
}

/* Browser.Dom's answer: ok, the text (n bytes) as the result; else the text (the id) as the failure */
static void fmn_bx_dom_done(size_t i, int ok, const char *p, size_t n) {
  fmn_proc *q = (fmn_proc *)fmn_bx_release(i);
  fmn_ref s = fmn_str_new(p, (int64_t)n);
  if (q->root != FMN_NONE && q->root->tag == FMN_TAG_TASK_BIND) fmn_sched_resume(q, ok ? fmn_task_succeed(fmn_w_p(s), 1) : fmn_task_fail(fmn_w_p(s), 1));
  else FMN_RC_DROP(s);
  FMN_RC_DROP(&q->h);
}

/* an animation frame: the request's process continues with the time */
static void fmn_bx_frame(int32_t token, int64_t time) {
  size_t i = fmn_bx_slot_of(token);
  fmn_proc *p;
  if (i == fmn_bx_len || fmn_bx[i].kind != FMN_BIND_BX_RAF) return;
  p = (fmn_proc *)fmn_bx_release(i);
  if (p->root != FMN_NONE && p->root->tag == FMN_TAG_TASK_BIND) fmn_sched_resume(p, fmn_task_succeed(fmn_w_i(time), 0));
  FMN_RC_DROP(&p->h);
}

#ifndef FMN_WASM_REACTOR
/* the native replay: a G line runs the event of the listener with that target and type (0: none is live); an F line every frame request */
static int fmn_bx_replay_global(const char *type, char target, const char *json) {
  size_t i, n = strlen(type);
  for (i = 0; i < fmn_bx_len; i++)
    if (fmn_bx[i].live && fmn_bx[i].kind == FMN_BIND_BX_ON) {
      fmn_proc *p = (fmn_proc *)fmn_bx[i].proc;
      fmn_string *s;
      if (p->root == FMN_NONE || p->root->tag != FMN_TAG_TASK_BIND) continue;
      s = FMN_STR(((fmn_task_bind *)p->root)->a.p);
      if ((size_t)s->len == n + 1 && s->data[0] == target && memcmp(s->data + 1, type, n) == 0) {
        fmn_bx_event(fmn_bx_token(i), 0, json, strlen(json));
        return 1;
      }
    }
  return 0;
}
static int fmn_bx_replay_frame(double ms) {
  size_t i;
  int any = 0;
  for (i = 0; i < fmn_bx_len; i++)
    if (fmn_bx[i].live && fmn_bx[i].kind == FMN_BIND_BX_RAF) { fmn_bx_frame(fmn_bx_token(i), fmn_time_now_ms()); any = 1; }
  (void)ms;
  return any;
}
/* a D line: the answer to the oldest pending Browser.Dom call (the host answers them in request order) */
static int fmn_bx_replay_dom(int ok, const char *text) {
  size_t i, best = fmn_bx_len;
  for (i = 0; i < fmn_bx_len; i++)
    if (fmn_bx[i].live && fmn_bx[i].kind == FMN_BIND_BX_DOM && (best == fmn_bx_len || fmn_bx[i].seq - fmn_bx[best].seq > 0x80000000u)) best = i;
  if (best == fmn_bx_len) return 0;
  fmn_bx_dom_done(best, ok, text, strlen(text));
  return 1;
}
#endif

#ifdef FMN_WASM_REACTOR
double fmn_wasm_next(void);
/* the shim's listener of a global event (Browser.Events): the snapshot is copied out before anything can grow the memory */
__attribute__((export_name("fmn_wasm_global_event"))) double fmn_wasm_global_event(int32_t token, int32_t id, const char *json, size_t n) {
  if (!fmn_wasm_enter("fmn_wasm_global_event: the program is not running")) { fmn_host_dom_end(id); return -2; }     /* R2 #5 */
  fmn_bx_event(token, id, json, n);
  fmn_wasm_leave();
  fflush(stdout);
  return fmn_wasm_next();
}
/* Browser.Dom: the host's answer in the animation frame after the request (ok 1: the result, 0: the failure, the n bytes at p) */
__attribute__((export_name("fmn_wasm_dom_done"))) double fmn_wasm_dom_done(int32_t token, int ok, const char *p, size_t n) {
  size_t i;
  if (!fmn_wasm_enter("fmn_wasm_dom_done: the program is not running")) return -2;     /* R2 #5 */
  i = fmn_bx_slot_of(token);
  if (i != fmn_bx_len && fmn_bx[i].kind == FMN_BIND_BX_DOM) fmn_bx_dom_done(i, ok, p, n);
  fmn_wasm_leave();
  fflush(stdout);
  return fmn_wasm_next();
}
/* the shim's animation frame callback for a rAF request: time is Date.now() */
__attribute__((export_name("fmn_wasm_raf"))) double fmn_wasm_raf(int32_t token, double time) {
  if (!fmn_wasm_enter("fmn_wasm_raf: the program is not running")) return -2;     /* R2 #5 */
  fmn_bx_frame(token, (int64_t)time);
  fmn_wasm_leave();
  fflush(stdout);
  return fmn_wasm_next();
}
#endif
