/* fic_browser.h -- DOM-d (docs/DOM-DESIGN.md section 8): the kernels of elm/browser's effect modules, compiled from their Elm source
 * (Browser.Events, Browser.AnimationManager) and of overlay/FicOverlayBrowser.elm's navigation. Emitted after the scheduler, only by a
 * browser program whose C calls fic_bx_ (Ficus.Mono.BrowserFx, which also patches runtime/fic_sched.h: the kinds below start in
 * fic_bx_start, a kill of a parked process comes to fic_bx_cancel, the platform's teardown calls fic_bx_teardown first).
 *
 *   Elm.Kernel.Browser.on node name sendToSelf: spawns a process whose binding (FIC_BIND_BX_ON) adds the listener and never completes
 *     (Elm's _Browser_on); the process waits in a slot of the table below. On the WASM reactor the import dom_listen adds it (node "d"
 *     the document, "w" the window, passive) and the shim's listener calls fic_wasm_global_event with the event's snapshot (DOM-c's
 *     partial objects): `sendToSelf event` runs in a new process (Elm's rawSpawn), so Browser.Events' onSelfMsg decodes the event
 *     while it is live (R2 #2: until it has decoded it, runtime/fic_bx_live.h). Killing the process removes the listener (dom_unlisten).
 *   decodeEvent (Browser.Events, fic_bx_decode): fic_jd_run with the misses (runtime/fic_vdom_event.h); a miss on the live
 *     event asks the shim for a larger snapshot of it (the import dom_more) and decodes again, so every decoder sees what Elm's sees.
 *   Elm.Kernel.Browser.rAF (): completes with Date.now() in the next animation frame (dom_raf; the shim's callback calls fic_wasm_raf,
 *     in the order of the requests, after the program's own frame request when a step asked for one first, as in Elm).
 *   Elm.Kernel.Browser.now (): completes at once with the time (Elm's _Browser_now: Date.now()).
 *   domCall op request (Browser.Dom, overlay): the host answers in the next animation frame, in request order as Elm's withNode and
 *     withWindow do (dom_call, fic_wasm_dom_done): a String (JSON of the values) or a failure (the id: NotFound).
 *   navigate op url (Browser.Navigation): history.pushState (0), replaceState (1), go (2: the Int in url), location = url (3), reload
 *     (4, 5 skipping the cache), then for 0 to 2 Elm's key(): onUrlChange of the location, sent at once inside the binding. The task
 *     never completes (Task.perform never).
 * Natively there is no host: a listener and an animation frame wait until the program ends (FIC_DOM_TRACE counts them), unless
 * FIC_DOM_EVENTS replays a WASM run's trace (runtime/fic_vdom_event.h: its G lines are events of the listener of that type and target,
 * its F lines animation frames); navigation changes the native location (runtime/fic_vdom_diff.h). */
#define FIC_BX_TABLE_H 1

typedef struct { fic_ref proc; uint32_t seq; uint16_t gen; uint8_t live, kind; } fic_bx_slot;

static fic_bx_slot *fic_bx;
static size_t fic_bx_len, fic_bx_cap;
static uint32_t fic_bx_seq;                              /* the order of the requests (Browser.Dom's answers come in it) */
static long fic_bx_n_listen, fic_bx_n_raf, fic_bx_n_events, fic_bx_n_more;

#ifdef FIC_WASM_REACTOR
__attribute__((import_module("ficus"), import_name("dom_listen"))) void fic_host_dom_listen(int target, const char *name, size_t n, int32_t token);
__attribute__((import_module("ficus"), import_name("dom_unlisten"))) void fic_host_dom_unlisten(int32_t token);
__attribute__((import_module("ficus"), import_name("dom_raf"))) void fic_host_dom_raf(int32_t token);
__attribute__((import_module("ficus"), import_name("dom_raf_cancel"))) void fic_host_dom_raf_cancel(int32_t token);
/* the live event's snapshot grown by the misses (JSON [[path..., key], ...]): its length, the bytes at *out (fic_wasm_alloc'd: freed
   here), or -1 when nothing new could be read; id: the event's (R2 #2: runtime/fic_bx_live.h) */
__attribute__((import_module("ficus"), import_name("dom_more"))) int32_t fic_host_dom_more(int32_t id, const char *miss, size_t n, char **out);
__attribute__((import_module("ficus"), import_name("nav"))) void fic_host_nav(int op, const char *url, size_t n);
/* Browser.Dom: "op<TAB>request", answered in the next animation frame by fic_wasm_dom_done (a killed request's answer is ignored) */
__attribute__((import_module("ficus"), import_name("dom_call"))) void fic_host_dom_call(const char *p, size_t n, int32_t token);
#endif

static int32_t fic_bx_token(size_t i) { return (int32_t)(((uint32_t)fic_bx[i].gen << 16) | (uint32_t)i); }
static size_t fic_bx_slot_of(int32_t token) {           /* the live slot of a token, else fic_bx_len */
  size_t i = (size_t)((uint32_t)token & 0xFFFFu);
  if (token <= 0 || i >= fic_bx_len || !fic_bx[i].live || fic_bx[i].gen != (uint16_t)((uint32_t)token >> 16)) return fic_bx_len;
  return i;
}
#ifndef FIC_WASM_REACTOR
static int fic_bx_replay_global(const char *type, char target, const char *json);
static int fic_bx_replay_frame(double ms);
static int fic_bx_replay_dom(int ok, const char *text);
#endif
static size_t fic_bx_take(fic_proc *p, int kind) {
  size_t i;
#ifndef FIC_WASM_REACTOR
  fic_vdev_global_fn = fic_bx_replay_global; fic_vdev_frame_fn = fic_bx_replay_frame;     /* the native replay (fic_vdom_event.h) */
  fic_vdev_dom_fn = fic_bx_replay_dom;
#endif
  for (i = 0; i < fic_bx_len && fic_bx[i].live; i++) {}
  if (i == fic_bx_len) {
    if (fic_bx_len == fic_bx_cap) {
      size_t cap = fic_bx_cap == 0 ? 16 : fic_bx_cap * 2;
      fic_bx_slot *t;
      if (cap > 65536) { fprintf(stderr, "fic_browser: more than 65536 listeners and frame requests\n"); abort(); }
      t = (fic_bx_slot *)realloc(fic_bx, cap * sizeof(fic_bx_slot));
      if (t == NULL) abort();
      fic_bx = t; fic_bx_cap = cap;
    }
    fic_bx[fic_bx_len].gen = 1; fic_bx[fic_bx_len].live = 0; fic_bx[fic_bx_len].proc = NULL;
    fic_bx_len++;
  }
  FIC_RC_DUP(&p->h);
  fic_bx[i].proc = &p->h; fic_bx[i].live = 1; fic_bx[i].kind = (uint8_t)kind; fic_bx[i].seq = fic_bx_seq++;
  p->timer = FIC_BX_PARKED;
  return i;
}
static fic_ref fic_bx_release(size_t i) {               /* the slot's count of the process goes to the caller */
  fic_ref p = fic_bx[i].proc;
  fic_bx[i].proc = NULL; fic_bx[i].live = 0;
  fic_bx[i].gen = (uint16_t)(fic_bx[i].gen % 32767u + 1u);
  ((fic_proc *)p)->timer = -1;
  return p;
}
static void fic_bx_unhost(size_t i) {
#ifdef FIC_WASM_REACTOR
  if (fic_bx[i].kind == FIC_BIND_BX_ON) fic_host_dom_unlisten(fic_bx_token(i));
  else if (fic_bx[i].kind == FIC_BIND_BX_RAF) fic_host_dom_raf_cancel(fic_bx_token(i));     /* Browser.Dom: Elm runs it anyway */
#else
  (void)i;
#endif
}

/* ---- the kernels ---- */
/* Elm.Kernel.Browser.on node name sendToSelf (node, name borrowed; f consumed): a Task of the listener's process */
static FIC_UNUSED fic_ref fic_bx_on(fic_ref node, fic_ref name, fic_ref f) {
  fic_string *a = FIC_STR(node), *b = FIC_STR(name);
  fic_ref s;
  char *t = (char *)malloc((size_t)(a->len + b->len) + 1);
  if (t == NULL) abort();
  memcpy(t, a->data, (size_t)a->len); memcpy(t + a->len, b->data, (size_t)b->len);
  s = fic_str_new(t, a->len + b->len);
  free(t);
  return fic_task_spawn(fic_task_bind_new(FIC_BIND_BX_ON, fic_w_p(s), fic_w_p(f), 2, 0));
}
static FIC_UNUSED fic_ref fic_bx_raf(void) { return fic_task_bind_new(FIC_BIND_BX_RAF, FIC_W_UNIT, FIC_W_UNIT, 0, 0); }
static FIC_UNUSED fic_ref fic_bx_now(void) { return fic_task_bind_new(FIC_BIND_BX_NOW, FIC_W_UNIT, FIC_W_UNIT, 0, 0); }
/* Browser.Dom (overlay domCall op req, both borrowed): a task of the host's answer (a String), or its failure (the id: NotFound) */
static FIC_UNUSED fic_ref fic_bx_dom(fic_ref op, fic_ref req) {
  fic_string *a = FIC_STR(op), *b = FIC_STR(req);
  fic_ref s;
  char *t = (char *)malloc((size_t)(a->len + b->len) + 2);
  if (t == NULL) abort();
  memcpy(t, a->data, (size_t)a->len); t[a->len] = '\t'; memcpy(t + a->len + 1, b->data, (size_t)b->len);
  s = fic_str_new(t, a->len + b->len + 1);
  free(t);
  return fic_task_bind_new(FIC_BIND_BX_DOM, fic_w_p(s), FIC_W_UNIT, 1, 0);
}
static FIC_UNUSED fic_ref fic_bx_nav(int64_t op, fic_ref url) { return fic_task_bind_new(FIC_BIND_BX_NAV, fic_w_p(url), FIC_W_UNIT, 1, (double)op); }

static void fic_bx_navigate(int op, fic_ref url) {
  fic_string *u = FIC_STR(url);
#ifdef FIC_WASM_REACTOR
  fic_host_nav(op, u->data, (size_t)u->len);
#else
  if (op == 0 || op == 1) fic_browser_loc_go(u->data, (size_t)u->len);
#endif
  if (op <= 2 && fic_browser_url_change_fn != NULL) fic_browser_url_change_fn();     /* Elm's key() */
}

/* a binding of the kinds above starts (from fic_sched_bind_async, patched) */
static void fic_bx_start(void *pv, void *bv) {
  fic_proc *p = (fic_proc *)pv;
  fic_task_bind *b = (fic_task_bind *)bv;
  size_t i;
  switch (b->kind) {
  case FIC_BIND_BX_NOW: fic_sched_resume(p, fic_task_succeed(fic_w_i(fic_time_now_ms()), 0)); return;
  case FIC_BIND_BX_NAV: fic_bx_navigate((int)b->ms, b->a.p); return;          /* never completes: the queue drops the process */
  case FIC_BIND_BX_ON:
    i = fic_bx_take(p, FIC_BIND_BX_ON);
    fic_bx_n_listen++;
#ifdef FIC_WASM_REACTOR
    {
      fic_string *s = FIC_STR(b->a.p);
      fic_host_dom_listen(s->data[0] == 'w' ? 1 : 0, s->data + 1, (size_t)s->len - 1, fic_bx_token(i));
    }
#endif
    return;
  case FIC_BIND_BX_RAF:
    i = fic_bx_take(p, FIC_BIND_BX_RAF);
    fic_bx_n_raf++;
#ifdef FIC_WASM_REACTOR
    fic_host_dom_raf(fic_bx_token(i));
#endif
    (void)i;
    return;
  case FIC_BIND_BX_DOM:
    i = fic_bx_take(p, FIC_BIND_BX_DOM);
#ifdef FIC_WASM_REACTOR
    fic_host_dom_call(FIC_STR(b->a.p)->data, (size_t)FIC_STR(b->a.p)->len, fic_bx_token(i));
#endif
    (void)i;
    return;
  default: fprintf(stderr, "internal: a binding of kind %u\n", (unsigned)b->kind); abort();
  }
}

/* a kill of a parked process (Process.kill: Browser.Events' onEffects, AnimationManager's) */
static void fic_bx_cancel(void *pv) {
  size_t i;
  for (i = 0; i < fic_bx_len; i++)
    if (fic_bx[i].live && fic_bx[i].proc == (fic_ref)pv) {
      fic_bx_unhost(i);
      FIC_RC_DROP(fic_bx_release(i));
      return;
    }
  ((fic_proc *)pv)->timer = -1;
}

/* the end of the program: the listeners and frame requests go, and so do the processes' bindings (their closures hold routers) */
static void fic_bx_teardown(void) {
  size_t i;
  const char *t;
  for (i = 0; i < fic_bx_len; i++)
    if (fic_bx[i].live) {
      fic_proc *p;
      fic_ref root;
      fic_bx_unhost(i);
      p = (fic_proc *)fic_bx_release(i);
      root = p->root; p->root = fic_none();
      FIC_RC_DROP(root);
      FIC_RC_DROP(&p->h);
    }
  free(fic_bx); fic_bx = NULL; fic_bx_len = fic_bx_cap = 0;
  fic_bx_live_clear();                                  /* R2 #2 */
  t = getenv("FIC_DOM_TRACE");
  if (t != NULL && t[0] == '1')
    fprintf(stderr, "dom globals: %ld listeners, %ld frame requests, %ld events, %ld snapshot extensions\n", fic_bx_n_listen, fic_bx_n_raf,
            fic_bx_n_events, fic_bx_n_more);
}

/* ---- the live events (fic_wasm_global_event; R2 #2: one entry per event until the manager has decoded it, runtime/fic_bx_live.h)
   and decodeEvent ---- */

/* Json.Decode.decodeValue with DOM-c's misses (dec, val borrowed): NULL and *out, or the Error (as fic_jd_decode_value) */
static FIC_UNUSED fic_ref fic_bx_decode(fic_ref dec, fic_ref val, fic_word *out) {
  int k = fic_bx_live_of(val);
  int32_t id = k >= 0 ? fic_bx_lv[k].id : 0;
  fic_ref v = k >= 0 ? fic_bx_lv[k].cur : val, err;
  char code = 'p';
  int round;
  FIC_RC_DUP(v);
  for (round = 0;; round++) {
    free(fic_vdev_miss.p); fic_sb_init(&fic_vdev_miss); fic_vdev_nmiss = 0;
    err = fic_vdev_run(dec, v, out, &code);
    k = id != 0 ? fic_bx_live_by_id(id) : -1;
    if (fic_vdev_nmiss == 0 || k < 0 || v != fic_bx_lv[k].cur || round >= 63) break;
#ifdef FIC_WASM_REACTOR
    {
      char *p = NULL;
      int32_t n;
      fic_ref text, nv;
      fic_sb_puts(&fic_vdev_miss, "]");
      n = fic_host_dom_more(id, fic_vdev_miss.p, (size_t)fic_vdev_miss.n, &p);
      if (n < 0 || p == NULL) break;
      text = fic_str_new(p, (int64_t)n);
      free(p);
      nv = fic_json_parse(text);
      FIC_RC_DROP(text);
      if (nv == NULL) break;
      fic_bx_n_more++;
      if (err != NULL) FIC_RC_DROP(err); else if (code == 'p') FIC_RC_DROP(out->p);
      FIC_RC_DROP(v);
      FIC_RC_DROP(fic_bx_lv[k].cur);
      fic_bx_lv[k].cur = nv;
      FIC_RC_DUP(nv);
      v = nv;
    }
#else
    break;
#endif
  }
  FIC_RC_DROP(v);
  free(fic_vdev_miss.p); fic_sb_init(&fic_vdev_miss); fic_vdev_nmiss = 0;
  return err;
}

/* a listener's event (the snapshot as JSON text of n bytes; id: the shim's name of the event, 0 natively): sendToSelf event in a new
   process. R2 #2: the event stays live (an entry of runtime/fic_bx_live.h) until the manager has decoded it, also across a budget
   stop of WASM-yield; without an entry the shim is told at once that the id is done */
static void fic_bx_event(int32_t token, int32_t id, const char *json, size_t n) {
  size_t i = fic_bx_slot_of(token);
  fic_proc *p;
  fic_ref text, ev, task, q;
  if (i == fic_bx_len || fic_bx[i].kind != FIC_BIND_BX_ON) goto none;
  p = (fic_proc *)fic_bx[i].proc;
  if (p->root == FIC_NONE || p->root->tag != FIC_TAG_TASK_BIND) goto none;
  text = fic_str_new(json, (int64_t)n);
  ev = fic_json_parse(text);
  FIC_RC_DROP(text);
  if (ev == NULL) goto none;
  fic_bx_n_events++;
#ifdef FIC_WASM_REACTOR
  fic_bx_live_add(ev, id);
#endif
  task = fic_ap1(((fic_task_bind *)p->root)->b.p, 1u, fic_w_p(ev)).p;
  q = fic_sched_raw_spawn(task);
  FIC_RC_DROP(q);
  return;
none:
#ifdef FIC_WASM_REACTOR
  fic_host_dom_end(id);
#endif
  (void)id;
}

/* Browser.Dom's answer: ok, the text (n bytes) as the result; else the text (the id) as the failure */
static void fic_bx_dom_done(size_t i, int ok, const char *p, size_t n) {
  fic_proc *q = (fic_proc *)fic_bx_release(i);
  fic_ref s = fic_str_new(p, (int64_t)n);
  if (q->root != FIC_NONE && q->root->tag == FIC_TAG_TASK_BIND) fic_sched_resume(q, ok ? fic_task_succeed(fic_w_p(s), 1) : fic_task_fail(fic_w_p(s), 1));
  else FIC_RC_DROP(s);
  FIC_RC_DROP(&q->h);
}

/* an animation frame: the request's process continues with the time */
static void fic_bx_frame(int32_t token, int64_t time) {
  size_t i = fic_bx_slot_of(token);
  fic_proc *p;
  if (i == fic_bx_len || fic_bx[i].kind != FIC_BIND_BX_RAF) return;
  p = (fic_proc *)fic_bx_release(i);
  if (p->root != FIC_NONE && p->root->tag == FIC_TAG_TASK_BIND) fic_sched_resume(p, fic_task_succeed(fic_w_i(time), 0));
  FIC_RC_DROP(&p->h);
}

#ifndef FIC_WASM_REACTOR
/* the native replay: a G line runs the event of the listener with that target and type (0: none is live); an F line every frame request */
static int fic_bx_replay_global(const char *type, char target, const char *json) {
  size_t i, n = strlen(type);
  for (i = 0; i < fic_bx_len; i++)
    if (fic_bx[i].live && fic_bx[i].kind == FIC_BIND_BX_ON) {
      fic_proc *p = (fic_proc *)fic_bx[i].proc;
      fic_string *s;
      if (p->root == FIC_NONE || p->root->tag != FIC_TAG_TASK_BIND) continue;
      s = FIC_STR(((fic_task_bind *)p->root)->a.p);
      if ((size_t)s->len == n + 1 && s->data[0] == target && memcmp(s->data + 1, type, n) == 0) {
        fic_bx_event(fic_bx_token(i), 0, json, strlen(json));
        return 1;
      }
    }
  return 0;
}
static int fic_bx_replay_frame(double ms) {
  size_t i;
  int any = 0;
  for (i = 0; i < fic_bx_len; i++)
    if (fic_bx[i].live && fic_bx[i].kind == FIC_BIND_BX_RAF) { fic_bx_frame(fic_bx_token(i), fic_time_now_ms()); any = 1; }
  (void)ms;
  return any;
}
/* a D line: the answer to the oldest pending Browser.Dom call (the host answers them in request order) */
static int fic_bx_replay_dom(int ok, const char *text) {
  size_t i, best = fic_bx_len;
  for (i = 0; i < fic_bx_len; i++)
    if (fic_bx[i].live && fic_bx[i].kind == FIC_BIND_BX_DOM && (best == fic_bx_len || fic_bx[i].seq - fic_bx[best].seq > 0x80000000u)) best = i;
  if (best == fic_bx_len) return 0;
  fic_bx_dom_done(best, ok, text, strlen(text));
  return 1;
}
#endif

#ifdef FIC_WASM_REACTOR
double fic_wasm_next(void);
/* the shim's listener of a global event (Browser.Events): the snapshot is copied out before anything can grow the memory */
__attribute__((export_name("fic_wasm_global_event"))) double fic_wasm_global_event(int32_t token, int32_t id, const char *json, size_t n) {
  if (!fic_wasm_enter("fic_wasm_global_event: the program is not running")) { fic_host_dom_end(id); return -2; }     /* R2 #5 */
  fic_bx_event(token, id, json, n);
  fic_wasm_leave();
  fflush(stdout);
  return fic_wasm_next();
}
/* Browser.Dom: the host's answer in the animation frame after the request (ok 1: the result, 0: the failure, the n bytes at p) */
__attribute__((export_name("fic_wasm_dom_done"))) double fic_wasm_dom_done(int32_t token, int ok, const char *p, size_t n) {
  size_t i;
  if (!fic_wasm_enter("fic_wasm_dom_done: the program is not running")) return -2;     /* R2 #5 */
  i = fic_bx_slot_of(token);
  if (i != fic_bx_len && fic_bx[i].kind == FIC_BIND_BX_DOM) fic_bx_dom_done(i, ok, p, n);
  fic_wasm_leave();
  fflush(stdout);
  return fic_wasm_next();
}
/* the shim's animation frame callback for a rAF request: time is Date.now() */
__attribute__((export_name("fic_wasm_raf"))) double fic_wasm_raf(int32_t token, double time) {
  if (!fic_wasm_enter("fic_wasm_raf: the program is not running")) return -2;     /* R2 #5 */
  fic_bx_frame(token, (int64_t)time);
  fic_wasm_leave();
  fflush(stdout);
  return fic_wasm_next();
}
#endif
