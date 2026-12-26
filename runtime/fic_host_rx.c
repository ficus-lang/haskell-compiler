/* fic_host_rx.c -- R4a: the end of a native reactor unit (runtime/fic_host.h, runtime/fic_host_pre.h): the WASM imports defined by
 * the host's hooks, and the exports fic_rx_* over the reactor's fic_wasm_* (gui-host docs/GUI-D-DESIGN.md section 1).
 *
 * Async dom_more (park and rerun). A Browser.Events decoder runs in the manager's onSelfMsg (Ficus.Mono.BrowserFx: decodeEvent is
 * runtime/fic_browser.h fic_bx_decode), which is pure. In WASM a miss asks the page synchronously (dom_more) and decodes again. Here
 * the miss is recorded and answered "nothing new" at once, so the decoders of that onSelfMsg finish on the snapshot they have and
 * all their misses are collected (one round trip for every subscription of the event). When the receive returns, its result (a task
 * not yet run) is dropped, the mail goes back to the front of the manager's mailbox, the manager waits at the head of the run queue,
 * the drain stops (fic_rx_yield_go), the dom_more hook gets the misses and the call returns -4. fic_rx_dom_more grows the live
 * event's snapshot (fic_bx_lv[k].cur, as the WASM path does) and resumes the drain: the receive runs again from the start, so the
 * value equals Elm's single run. While parked nothing else may step (the host holds its calls): Elm's order is the WASM order. A
 * "nothing new" answer (or 64 rounds) lets that event's decoders fail on their misses, as WASM's -1 does.
 *
 * Sync decodes during a slice (rev 523 item 5): the drain's budget check calls the decode_poll hook at every step.
 * Watches: the fds of runtime/fic_loop.h (fic_loop_watch) are reported to the host after every call; fic_post's wake fd is id 0.
 * R6: the location is the start href; nav_href answers from it; pushUrl and replaceUrl resolve against it. */
#undef fic_wasm_yield_go
#undef FIC_RXG_
#undef FIC_RXG_void
#undef fic_sched_receive
#undef FIC_RXR_fic_proc
#undef FIC_RXR_p
#undef fic_wasm_out
#undef fic_wasm_bind_async
#undef FIC_RXB_void
#undef FIC_RXB_p
#undef FIC_RXB_q

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static fic_rx_hooks fic_rx_k;                   /* the host's hooks (a copy) */
#define FIC_RX_HOOK(name, args) do { if (fic_rx_k.name != NULL) fic_rx_k.name args; } while (0)

#ifdef FIC_SCHED_H
/* T1c-4: the bindings that wait. On a worker the host's table and hooks are out of reach: every binding but a sleep is posted to the
   program thread, where it comes here again (runtime/fic_mt_work.h); the cancel of a posted one too */
static void fic_rx_bind_async(void *p, void *b) {
#ifdef FIC_MT_WORKERS
  if (fic_mt_bind_hook(p, b)) return;
#endif
  fic_wasm_bind_async_wasm(p, b);
}
#endif

/* ---- R6: the location ---- */

static char *fic_rx_href;
static size_t fic_rx_href_n;

static void fic_rx_href_set(const char *p, size_t n) {
  char *q = (char *)malloc(n + 1);
  if (q == NULL) abort();
  memcpy(q, p, n); q[n] = 0;
  free(fic_rx_href); fic_rx_href = q; fic_rx_href_n = n;
}

typedef struct { const char *s; size_t n; int has; } fic_rx_part;
typedef struct { fic_rx_part scheme, auth, path, query, frag; } fic_rx_url;

/* RFC 3986 appendix B */
static void fic_rx_url_parse(const char *u, size_t n, fic_rx_url *r) {
  size_t i = 0, j;
  memset(r, 0, sizeof *r);
  for (j = 0; j < n && u[j] != ':' && u[j] != '/' && u[j] != '?' && u[j] != '#'; j++) {}
  if (j > 0 && j < n && u[j] == ':' && isalpha((unsigned char)u[0])) {
    size_t k;
    for (k = 1; k < j && (isalnum((unsigned char)u[k]) || u[k] == '+' || u[k] == '-' || u[k] == '.'); k++) {}
    if (k == j) { r->scheme.s = u; r->scheme.n = j; r->scheme.has = 1; i = j + 1; }
  }
  if (i + 1 < n && u[i] == '/' && u[i + 1] == '/') {
    for (j = i + 2; j < n && u[j] != '/' && u[j] != '?' && u[j] != '#'; j++) {}
    r->auth.s = u + i + 2; r->auth.n = j - i - 2; r->auth.has = 1; i = j;
  }
  for (j = i; j < n && u[j] != '?' && u[j] != '#'; j++) {}
  r->path.s = u + i; r->path.n = j - i; r->path.has = 1; i = j;
  if (i < n && u[i] == '?') {
    for (j = i + 1; j < n && u[j] != '#'; j++) {}
    r->query.s = u + i + 1; r->query.n = j - i - 1; r->query.has = 1; i = j;
  }
  if (i < n && u[i] == '#') { r->frag.s = u + i + 1; r->frag.n = n - i - 1; r->frag.has = 1; }
}

/* RFC 3986 5.2.4: the path p (n bytes) without its "." and ".." segments, appended to out */
static void fic_rx_dots(fic_sb *out, const char *p, size_t n) {
  char *in = (char *)malloc(n + 1), *o = (char *)malloc(n + 1);
  size_t a = 0, on = 0;
  if (in == NULL || o == NULL) abort();
  memcpy(in, p, n);
  while (a < n) {
    size_t rest = n - a;
    if (rest >= 3 && memcmp(in + a, "../", 3) == 0) a += 3;
    else if (rest >= 2 && memcmp(in + a, "./", 2) == 0) a += 2;
    else if (rest >= 3 && memcmp(in + a, "/./", 3) == 0) a += 2;
    else if (rest == 2 && memcmp(in + a, "/.", 2) == 0) { a += 1; in[a] = '/'; }
    else if (rest >= 4 && memcmp(in + a, "/../", 4) == 0) { a += 3; while (on > 0 && o[on - 1] != '/') on--; if (on > 0) on--; }
    else if (rest == 3 && memcmp(in + a, "/..", 3) == 0) { a += 2; in[a] = '/'; while (on > 0 && o[on - 1] != '/') on--; if (on > 0) on--; }
    else if ((rest == 1 && in[a] == '.') || (rest == 2 && memcmp(in + a, "..", 2) == 0)) a = n;
    else {
      if (in[a] == '/') o[on++] = in[a++];
      while (a < n && in[a] != '/') o[on++] = in[a++];
    }
  }
  fic_sb_putn(out, o, (int64_t)on);
  free(in); free(o);
}

static int fic_rx_special(const fic_rx_part *s) {         /* the URL standard's special schemes: an empty path is "/" */
  static const char *const names[] = { "http", "https", "ws", "wss", "ftp", "file" };
  size_t i, k;
  for (i = 0; i < sizeof names / sizeof names[0]; i++) {
    if (strlen(names[i]) != s->n) continue;
    for (k = 0; k < s->n && tolower((unsigned char)s->s[k]) == names[i][k]; k++) {}
    if (k == s->n) return 1;
  }
  return 0;
}

/* pushUrl, replaceUrl: the location becomes the reference u (n bytes) resolved against it (RFC 3986 5.2.2) */
static void fic_rx_href_go(const char *u, size_t n) {
  fic_rx_url b, r;
  const fic_rx_part *scheme, *auth, *query;
  fic_sb t, path;
  fic_rx_url_parse(fic_rx_href, fic_rx_href_n, &b);
  fic_rx_url_parse(u, n, &r);
  fic_sb_init(&t); fic_sb_init(&path);
  if (r.scheme.has) { scheme = &r.scheme; auth = &r.auth; fic_rx_dots(&path, r.path.s, r.path.n); query = &r.query; }
  else {
    scheme = &b.scheme;
    if (r.auth.has) { auth = &r.auth; fic_rx_dots(&path, r.path.s, r.path.n); query = &r.query; }
    else {
      auth = &b.auth;
      if (r.path.n == 0) { fic_sb_putn(&path, b.path.s, (int64_t)b.path.n); query = r.query.has ? &r.query : &b.query; }
      else {
        if (r.path.s[0] == '/') fic_rx_dots(&path, r.path.s, r.path.n);
        else {                                             /* 5.2.3: merge */
          fic_sb m;
          size_t keep = b.path.n;
          fic_sb_init(&m);
          if (b.auth.has && b.path.n == 0) fic_sb_puts(&m, "/");
          else { while (keep > 0 && b.path.s[keep - 1] != '/') keep--; fic_sb_putn(&m, b.path.s, (int64_t)keep); }
          fic_sb_putn(&m, r.path.s, (int64_t)r.path.n);
          fic_rx_dots(&path, m.p, (size_t)m.n);
          free(m.p);
        }
        query = &r.query;
      }
    }
  }
  if (scheme->has) { fic_sb_putn(&t, scheme->s, (int64_t)scheme->n); fic_sb_puts(&t, ":"); }
  if (auth->has) { fic_sb_puts(&t, "//"); fic_sb_putn(&t, auth->s, (int64_t)auth->n); }
  if (path.n == 0 && auth->has && scheme->has && fic_rx_special(scheme)) fic_sb_puts(&t, "/");
  else fic_sb_putn(&t, path.p, path.n);
  if (query->has) { fic_sb_puts(&t, "?"); fic_sb_putn(&t, query->s, (int64_t)query->n); }
  if (r.frag.has) { fic_sb_puts(&t, "#"); fic_sb_putn(&t, r.frag.s, (int64_t)r.frag.n); }
  fic_rx_href_set(t.p != NULL ? t.p : "", (size_t)t.n);
  free(t.p); free(path.p);
}

/* ---- the parked decode (Browser.Events, async dom_more) ---- */

static struct {
  int on;                    /* a decode is parked: the drain stops, the calls that step are refused */
  int armed;                 /* a manager's receive of a self message runs (a miss may park it) */
  int asked;                 /* that receive recorded misses */
  int32_t id;                /* the event of the misses */
  int32_t nomore;            /* the event whose misses fail at once (the host had nothing new, or the rounds are spent) */
  int rounds;
  fic_sb miss;               /* the misses, merged: "[...],[...]" */
  fic_ref proc;              /* the parked manager (a count; it also waits at the head of the run queue) */
  fic_ref mhead;             /* its mailbox while parked: the mail of the receive first */
  fic_hdr *mtail;
} fic_rx_pk;
static FIC_UNUSED int fic_rx_polling;

#ifdef FIC_SCHED_H
static void fic_rx_rq_front(fic_ref p) {                 /* p (a count) at the head of the run queue */
  fic_rq_push(p);                                        /* grows the ring when it is full; p is at its back */
  fic_rq_len--;
  fic_rq_head = (fic_rq_head + fic_rq_cap - 1) % fic_rq_cap;
  fic_rq[fic_rq_head] = p;
  fic_rq_len++;
}

static fic_ref fic_rx_receive(fic_proc *p, fic_task_recv *r, fic_mail *m) {
  fic_ref res;
  int was = fic_rx_pk.armed;
#ifdef FIC_MT_WORKERS
  if (fic_mt_self != 0) return fic_sched_receive_real(p, r, m);     /* T1c-4: a worker has no event to decode: a process's mail */
#endif
  if (m->kind != FIC_MAIL_SELF) return fic_sched_receive_real(p, r, m);
  fic_rx_pk.armed = 1; fic_rx_pk.asked = 0;
  if (fic_rx_pk.miss.p == NULL) fic_sb_init(&fic_rx_pk.miss);   /* (a buffer of capacity 0 cannot grow) */
  fic_rx_pk.miss.n = 0;
  res = fic_sched_receive_real(p, r, m);
  fic_rx_pk.armed = was;
  if (!fic_rx_pk.asked) { fic_rx_pk.rounds = 0; fic_rx_pk.nomore = 0; return res; }
  FIC_RC_DROP(res);                                      /* the task of onSelfMsg, not run: a pure value */
  FIC_RC_DUP(&m->h);                                     /* fic_sched_step drops the mail and the receive task once each */
  FIC_RC_DUP((fic_ref)r);
  FIC_RC_DROP(m->next);
  m->next = p->mbox;                                     /* the mails after it (the mailbox's count passes to the mail) */
  fic_rx_pk.mhead = &m->h;
  fic_rx_pk.mtail = p->mtail != NULL ? p->mtail : &m->h;
  p->mbox = fic_none(); p->mtail = NULL;                 /* empty while parked: the step ends at the receive */
  FIC_RC_DUP(&p->h); FIC_RC_DUP(&p->h);
  fic_rx_pk.proc = &p->h;
  fic_rx_rq_front(&p->h);
  fic_rx_pk.on = 1;
  fic_rx_pk.rounds++;
  fic_wy_stopped = 1;                                    /* work waits: the runtime's loops defer behind it */
  {
    fic_sb q;
    fic_sb_init(&q);
    fic_sb_puts(&q, "[");
    fic_sb_putn(&q, fic_rx_pk.miss.p, fic_rx_pk.miss.n);
    fic_sb_puts(&q, "]");
    FIC_RX_HOOK(dom_more, (fic_rx_k.h, fic_rx_pk.id, q.p, (size_t)q.n));
    free(q.p);
  }
  return (fic_ref)r;                                     /* the process waits in its receive */
}

/* the mailbox back, the parked count dropped (the process stays at the head of the queue) */
static void fic_rx_unpark(void) {
  fic_proc *p = (fic_proc *)fic_rx_pk.proc;
  if (!fic_rx_pk.on) return;
  if (p->mbox == FIC_NONE) { FIC_RC_DROP(p->mbox); p->mbox = fic_rx_pk.mhead; p->mtail = fic_rx_pk.mtail; }
  else {                                                 /* mails sent while parked go after the kept ones */
    fic_mail *t = (fic_mail *)fic_rx_pk.mtail;
    FIC_RC_DROP(t->next);
    t->next = p->mbox;
    p->mbox = fic_rx_pk.mhead;
  }
  fic_rx_pk.on = 0;
  fic_rx_pk.proc = NULL; fic_rx_pk.mhead = NULL; fic_rx_pk.mtail = NULL;
  FIC_RC_DROP(&p->h);
}
#endif

/* the drain's check before every step (WasmYield's `fic_wasm_yield_go()`) */
/* GUI-R4g: fic_rx_out_yield (inside the port_out hook) ends the call at the next yield check, right after that port's delivery
   (fic_wy_spent: -3 when work is left), and opens the nested window: the host's fic_rx_send calls before any other call that runs
   the program run as Elm's send from inside a subscriber (fic_rx_nested_send) */
static int fic_rx_in_out;              /* inside the port_out hook */
static int fic_rx_nest;                /* the nested window is open */
void fic_rx_out_yield(void) {
#ifdef FIC_SCHED_H
  if (fic_rx_in_out == 0) return;      /* only from inside the port_out hook */
  fic_wy_spent = 1;
  fic_wy_hold_timers = 1;              /* GUI-R4f2: no other timer before the subscriber's sends (GuiPorts outs[42]) */
  fic_rx_nest = 2;                     /* opened by this call: fic_rx_done keeps it */
#endif
}
static int fic_rx_nesting;             /* a nested send runs */

static int fic_rx_yield_go(void) {
#ifdef FIC_SCHED_H
  if (fic_rx_pk.on) { fic_wy_stopped = 1; return 0; }
  if (fic_rx_k.decode_poll != NULL && !fic_rx_polling) {
    fic_rx_polling = 1;
    fic_rx_k.decode_poll(fic_rx_k.h);
    fic_rx_polling = 0;
  }
  return fic_wasm_yield_go_wasm();
#else
  return 1;
#endif
}

/* ---- the watched fds (runtime/fic_loop.h) ---- */

#ifdef FIC_LOOP_H
static int32_t *fic_rx_wids;
static size_t fic_rx_nwid, fic_rx_capwid;
static int fic_rx_wake;
#ifdef _WIN32                                  /* WIN-B (RW1): unwatch names the handle and its kind too */
typedef struct { intptr_t handle; int kind; } fic_rx_wh;
static fic_rx_wh *fic_rx_whs;                  /* beside fic_rx_wids */
#define FIC_RX_UNWATCH(i) FIC_RX_HOOK(unwatch, (fic_rx_k.h, fic_rx_whs[i].handle, fic_rx_whs[i].kind, fic_rx_wids[i]))
#define FIC_RX_WAKE_ON() FIC_RX_HOOK(watch, (fic_rx_k.h, (intptr_t)fic_post_ev, FIC_WATCH_HANDLE, POLLIN, 0))
#define FIC_RX_WAKE_OFF() FIC_RX_HOOK(unwatch, (fic_rx_k.h, (intptr_t)fic_post_ev, FIC_WATCH_HANDLE, 0))
#else
#define FIC_RX_UNWATCH(i) FIC_RX_HOOK(unwatch, (fic_rx_k.h, fic_rx_wids[i]))
#define FIC_RX_WAKE_ON() FIC_RX_HOOK(watch, (fic_rx_k.h, fic_post_fd[0], POLLIN, 0))
#define FIC_RX_WAKE_OFF() FIC_RX_HOOK(unwatch, (fic_rx_k.h, 0))
#endif

/* the unwatches first, then the watches: fic_host.h promises it (a closed handle's number can be a new one's) */
static void fic_rx_sync_watches(void) {
  size_t i, j;
  for (i = 0; i < fic_rx_nwid;) {
    if (fic_loop_find(fic_rx_wids[i]) == NULL) {
      FIC_RX_UNWATCH(i);
      fic_rx_wids[i] = fic_rx_wids[--fic_rx_nwid];
#ifdef _WIN32
      fic_rx_whs[i] = fic_rx_whs[fic_rx_nwid];
#endif
    } else i++;
  }
  for (j = 0; j < fic_loop_nw; j++) {
    int32_t id = (int32_t)fic_loop_ws[j].id;
    for (i = 0; i < fic_rx_nwid && fic_rx_wids[i] != id; i++) {}
    if (i < fic_rx_nwid) continue;
    if (fic_rx_nwid == fic_rx_capwid) {
      size_t cap = fic_rx_capwid == 0 ? 8 : 2 * fic_rx_capwid;
      int32_t *t = (int32_t *)realloc(fic_rx_wids, cap * sizeof *t);
      if (t == NULL) abort();
      fic_rx_wids = t; fic_rx_capwid = cap;
#ifdef _WIN32
      fic_rx_whs = (fic_rx_wh *)realloc(fic_rx_whs, cap * sizeof *fic_rx_whs);
      if (fic_rx_whs == NULL) abort();
#endif
    }
    fic_rx_wids[fic_rx_nwid++] = id;
#ifdef _WIN32
    fic_rx_whs[fic_rx_nwid - 1].handle = fic_loop_ws[j].fd; fic_rx_whs[fic_rx_nwid - 1].kind = fic_loop_ws[j].kind;
    FIC_RX_HOOK(watch, (fic_rx_k.h, fic_loop_ws[j].fd, fic_loop_ws[j].kind, fic_loop_ws[j].events, id));
#else
    FIC_RX_HOOK(watch, (fic_rx_k.h, fic_loop_ws[j].fd, fic_loop_ws[j].events, id));
#endif
  }
}
static void fic_rx_unwatch_all(void) {
  size_t i;
  for (i = 0; i < fic_rx_nwid; i++) FIC_RX_UNWATCH(i);
  fic_rx_nwid = 0;
  if (fic_rx_wake) { FIC_RX_WAKE_OFF(); fic_rx_wake = 0; }
}
#else
static void fic_rx_sync_watches(void) { }
static void fic_rx_unwatch_all(void) { }
#endif

/* ---- the imports ---- */

#ifdef FIC_PORTS_API_H
/* W3 attachments with native pointers: the raw vectors of v in fic_wasm_json_out's order (pre-order, items in order) */
static void fic_rx_vec_put(fic_rx_vec **a, size_t *na, size_t *cap, fic_ref v) {
  enum fic_el elem;
  size_t n;
  const void *p = fic_hv_vector(v, &elem, &n);
  if (*na == *cap) {
    *cap = *cap != 0 ? 2 * *cap : 8;
    *a = (fic_rx_vec *)realloc(*a, *cap * sizeof **a);
    if (*a == NULL) abort();
  }
  (*a)[*na].elem = (uint32_t)elem; (*a)[*na].len = (uint32_t)n; (*a)[*na].data = p;
  (*na)++;
}
static void fic_wasm_out(void *env, fic_hv v) {
  size_t n, na = 0, cap = 0;
  fic_rx_vec *a = NULL;
  struct fic_wasm_atts t = { NULL, 0, 0 };
  char *j = fic_wasm_json_out(v, &n, &t);                /* the text; t's words are WASM's (32 bit pointers): unused */
  if (t.n != 0) {
    fic_pv_stack s = { NULL, 0, 0 };
    if (v->tag == FIC_TAG_HV_VEC) fic_rx_vec_put(&a, &na, &cap, v);
    else if (fic_pv_is_container(v)) fic_pv_push(&s, v, fic_pv_len(v));
    while (s.n > 0) {
      fic_pv_frame *f = &s.f[s.n - 1];
      fic_ref c;
      if (f->i >= f->n) { s.n--; continue; }
      c = fic_pv_item(f->c, f->i++);
      if (c->tag == FIC_TAG_HV_VEC) fic_rx_vec_put(&a, &na, &cap, c);
      else if (fic_pv_is_container(c)) fic_pv_push(&s, c, fic_pv_len(c));
    }
    free(s.f);
  }
  fflush(stdout);                                        /* Debug.log text before the port message */
  fic_rx_in_out++;
  FIC_RX_HOOK(port_out, (fic_rx_k.h, (int)(intptr_t)env, j, n, a, na));
  fic_rx_in_out--;
  free(a); free(j); free(t.a);
}
#endif
/* the WASM subscriber's import (unused natively: fic_wasm_out above replaces its caller) */
void fic_host_port_out(int port, const char *p, size_t n, const uint32_t *att, size_t natt) {
  (void)att;
  if (natt != 0) abort();
  FIC_RX_HOOK(port_out, (fic_rx_k.h, port, p, n, NULL, 0));
}

#ifdef FIC_SCHED_H
void fic_host_start(const char *kind, size_t klen, const char *req, size_t rlen, int32_t token) {
  FIC_RX_HOOK(host_start, (fic_rx_k.h, kind, klen, req, rlen, token));
}
void fic_host_cancel(int32_t token) { FIC_RX_HOOK(host_cancel, (fic_rx_k.h, token)); }
#endif
#ifdef FIC_BIND_HTTP
void fic_http_start(const char *req, size_t n, int32_t token) { FIC_RX_HOOK(http_start, (fic_rx_k.h, req, n, token)); }
#endif
#ifdef FIC_FILE_H
void fic_wf_import_hold(int32_t file) { FIC_RX_HOOK(file_hold, (fic_rx_k.h, file)); }
void fic_wf_import_release(int32_t file) { FIC_RX_HOOK(file_release, (fic_rx_k.h, file)); }
void fic_wf_import_read(int32_t op, int32_t file, int32_t token) { FIC_RX_HOOK(file_read, (fic_rx_k.h, op, file, token)); }
void fic_wf_import_select(int32_t multiple, const char *accept, size_t n, int32_t token) {
  FIC_RX_HOOK(file_select, (fic_rx_k.h, multiple, accept, n, token));
}
void fic_wf_import_download(const char *what, size_t wn, const char *p, size_t n) {
  FIC_RX_HOOK(file_download, (fic_rx_k.h, what, wn, p, n));
}
#endif

/* WEB-misc's host_zone (Ficus.Mono.WebMisc.patchZone): the program's own zone, as the native target reads it (fic_sched.h's
   fic_zone_offset and fic_zone_name); the name's length, its first cap bytes at buf */
int fic_host_zone(int32_t *offset, char *buf, int cap) {
  const char *tz = getenv("TZ");
  char lk[256];
  const char *name = "";
  size_t n;
#ifdef FIC_SCHED_H
  time_t t = (time_t)(fic_time_now_ms() / 1000);
#else
  time_t t = time(NULL);
#endif
  struct tm lt, gt;
  *offset = 0;
  if (localtime_r(&t, &lt) != NULL && gmtime_r(&t, &gt) != NULL) {
    int64_t days = lt.tm_year != gt.tm_year ? (lt.tm_year > gt.tm_year ? 1 : -1) : (int64_t)(lt.tm_yday - gt.tm_yday);
    *offset = (int32_t)(days * 1440 + (int64_t)(lt.tm_hour - gt.tm_hour) * 60 + (int64_t)(lt.tm_min - gt.tm_min));
  }
  if (tz != NULL && *tz == ':') tz++;
#ifdef _WIN32                                               /* WIN-C (fic_win_zone.h) */
  { int64_t m; if (tz != NULL && fic_win_zone_at(tz, (double)t * 1000, &m)) *offset = (int32_t)m; }
#endif
  if (tz != NULL && *tz != 0 && strchr(tz, ',') == NULL) name = tz;
#ifdef _WIN32
  else if (fic_win_zone_name(lk, (int)sizeof lk)) name = strcmp(lk, "Etc/UTC") == 0 ? "UTC" : lk;
#else
  else {
    ssize_t k = readlink("/etc/localtime", lk, sizeof lk - 1);
    if (k > 0) {
      const char *z;
      lk[k] = 0;
      z = strstr(lk, "zoneinfo/");
      if (z != NULL) name = z + 9;
    }
  }
#endif
  n = strlen(name);
  if (cap > 0) memcpy(buf, name, n < (size_t)cap ? n : (size_t)cap);
  return (int)n;
}

#ifdef FIC_VDEV_FACT
void fic_host_dom_patch(const uint8_t *p, size_t n) { FIC_RX_HOOK(dom_patch, (fic_rx_k.h, p, n)); }
void fic_host_dom_step(int bits) { FIC_RX_HOOK(dom_step, (fic_rx_k.h, bits)); }
void fic_host_dom_title(const char *p, size_t n) { FIC_RX_HOOK(dom_title, (fic_rx_k.h, p, n)); }
/* R6: location.href, from the start href and the program's own navigation */
int32_t fic_host_nav_href(char *buf, size_t cap) {
  if (fic_rx_href == NULL) fic_rx_href_set("http://localhost/", 17);
  if (fic_rx_href_n <= cap) memcpy(buf, fic_rx_href, fic_rx_href_n);
  return (int32_t)fic_rx_href_n;
}
#endif
#ifdef FIC_BX_TABLE_H
void fic_host_dom_listen(int target, const char *name, size_t n, int32_t token) {
  FIC_RX_HOOK(dom_listen, (fic_rx_k.h, target, name, n, token));
}
void fic_host_dom_unlisten(int32_t token) { FIC_RX_HOOK(dom_unlisten, (fic_rx_k.h, token)); }
void fic_host_dom_raf(int32_t token) { FIC_RX_HOOK(dom_raf, (fic_rx_k.h, token)); }
void fic_host_dom_raf_cancel(int32_t token) { FIC_RX_HOOK(dom_raf_cancel, (fic_rx_k.h, token)); }
void fic_host_dom_call(const char *p, size_t n, int32_t token) { FIC_RX_HOOK(dom_call, (fic_rx_k.h, p, n, token)); }
void fic_host_dom_end(int32_t id) { FIC_RX_HOOK(dom_end, (fic_rx_k.h, id)); }
/* pushUrl and replaceUrl change the location here, before the program reads it (Elm's key() follows at once) */
void fic_host_nav(int op, const char *url, size_t n) {
  if (op == 0 || op == 1) {
    if (fic_rx_href == NULL) fic_rx_href_set("http://localhost/", 17);
    fic_rx_href_go(url, n);
  }
  FIC_RX_HOOK(nav, (fic_rx_k.h, op, url, n));
}
/* a decoder's misses (JSON [[...], ...]): recorded for the park (fic_rx_receive); the decode goes on with what it has */
int32_t fic_host_dom_more(int32_t id, const char *miss, size_t n, char **out) {
  *out = NULL;
  if (!fic_rx_pk.armed || id == 0 || id == fic_rx_pk.nomore) return -1;
  if (fic_rx_pk.asked && id != fic_rx_pk.id) return -1;  /* another event: the next round asks for it */
  if (n > 2 && miss[0] == '[' && miss[n - 1] == ']') {
    if (fic_rx_pk.miss.n != 0) fic_sb_puts(&fic_rx_pk.miss, ",");
    fic_sb_putn(&fic_rx_pk.miss, miss + 1, (int64_t)(n - 2));
  }
  fic_rx_pk.asked = 1;
  fic_rx_pk.id = id;
  return -1;
}
#endif

/* ---- R5b: the budget of one call (fic_rx_budget) ---- */

static int fic_rx_bud_on;                       /* fic_wy_max and fic_wy_slice hold the budget's values until the call ends */
static long fic_rx_bud_max;
static double fic_rx_bud_slice;

static void fic_rx_budget_end(void) {
#ifdef FIC_SCHED_H
  if (!fic_rx_bud_on) return;
  fic_rx_bud_on = 0;
  fic_wy_max = fic_rx_bud_max;
  fic_wy_slice = fic_rx_bud_slice;
#endif
}

/* the next call that runs the program gets a slice of ms instead of FIC_WASM_SLICE_MS (FIC_TIME: the step count scaled to it;
   FIC_WASM_YIELD_STEPS, a test's forced count, stays; with yielding off nothing changes); <= 0: the configured slice */
void fic_rx_budget(double ms) {
#ifdef FIC_SCHED_H
  const char *s = getenv("FIC_WASM_YIELD_STEPS");
  fic_rx_budget_end();
  if (!(ms > 0)) return;
  if (!fic_wy_ready) fic_wy_config();
  fic_rx_bud_on = 1;
  fic_rx_bud_max = fic_wy_max;
  fic_rx_bud_slice = fic_wy_slice;
  if (s != NULL && *s != 0) return;
  if (fic_wy_max > 0) {
    fic_wy_max = (long)((double)fic_wy_max * ms / FIC_WASM_SLICE_MS);
    if (fic_wy_max < 1) fic_wy_max = 1;
  } else if (fic_wy_slice > 0) fic_wy_slice = ms;
#else
  (void)ms;
#endif
}

/* ---- the exports ---- */

/* the result of a call that runs the program. R4d: under FIC_TIME a delay is the virtual one, the earliest deadline - now (the
   reactor's fic_wasm_next says 0 there: the WASM player's convention, kept for the WASM pages). due: fic_rx_tick and fic_rx_continue */
static double fic_rx_done_at(double r, int due) {
#ifdef FIC_SCHED_H
  /* GUI-R4f: under FIC_TIME, the timers already due at the clock (left by a tick whose drain stopped on its budget, or due when a
     slice ended) run here, at the same virtual instant, as Elm's setTimeout callbacks of one instant do; so a tick's or a
     continuation's result >= 0 is never a due timer (0 is not "answer with setTimeout(0)"). The tick has its own budget: -3 ends
     the loop (fic_rx_continue goes on). GUI-R4f2: only in a tick or a continuation: inside an event, a send or any other call, a
     timer due at the clock runs after the call, as Elm's runs after the listener (the result 0: tick at this instant); and not
     after fic_rx_out_yield: the due timers wait for the subscriber's sends (-3, then fic_rx_continue runs them) */
  if (due) {
    while (fic_rx_nest != 2 && r >= 0 && fic_clock_virtual == 1 && !fic_rx_pk.on && fic_wasm_started && !fic_wasm_stopping
           && fic_wasm_depth == 0 && fic_tm_len != 0 && fic_tm[0].deadline <= fic_clock_vnow)
      r = fic_wasm_tick();
    if (fic_rx_nest == 2 && r >= 0 && fic_clock_virtual == 1 && !fic_rx_pk.on && fic_tm_len != 0
        && fic_tm[0].deadline <= fic_clock_vnow)
      r = -3;
  }
  fic_wy_hold_timers = 0;
#endif
  fic_rx_nest = fic_rx_nest == 2 || (fic_rx_nest == 1 && fic_rx_nesting) ? 1 : 0;   /* GUI-R4g: any other call closes the window */
  fic_rx_nesting = 0;
  fic_rx_sync_watches();
  fic_rx_budget_end();
  if (r == -2) return -2;
  if (fic_rx_pk.on) return -4;
#ifdef FIC_MT_WORKERS
  if (fic_mt_rx_head != NULL) return -3;                 /* T1c-4: items of the workers wait for fic_rx_continue */
#endif
#ifdef FIC_SCHED_H
  if (r >= 0 && fic_clock_virtual == 1 && fic_tm_len != 0) {
    r = fic_tm[0].deadline - fic_loop_now();
    if (r < 0) r = 0;
  }
#endif
  return r;
}
static double fic_rx_done(double r) { return fic_rx_done_at(r, 0); }
static int fic_rx_held(const char *what) {
  if (!fic_rx_pk.on) return 0;
  fic_rx_budget_end();
  fic_wasm_fail(FIC_E_INVALID, what);
  return 1;
}
/* GUI-U1: an id, ticket or token the program did not issue (runtime/fic_host_ids.c): counted, nothing else; the result of a call
   with nothing to do */
static double fic_rx_ignored(void) {
  double r;
  fic_rx_n_unknown++;
  if (fic_rx_pk.on) return -4;                           /* no state changes: not the R4g window, the budget or the watches */
#ifdef FIC_MT_WORKERS
  if (fic_mt_rx_head != NULL) return -3;                 /* as fic_rx_done_at: items of the workers wait for fic_rx_continue */
#endif
  r = fic_wasm_next();
#ifdef FIC_SCHED_H
  if (r >= 0 && fic_clock_virtual == 1 && fic_tm_len != 0) {   /* R4d, as fic_rx_done */
    r = fic_tm[0].deadline - fic_loop_now();
    if (r < 0) r = 0;
  }
#endif
  return r;
}

#define FIC_RX_HELD(name) fic_rx_held(name ": called while a decode waits for fic_rx_dom_more (-4): hold the call until then")

double fic_rx_start(const fic_rx_hooks *k, const char *flags, size_t n, int given, const char *href, size_t hn) {
  const char *e = getenv("FIC_LOCATION");
  if (fic_wasm_started) return fic_wasm_fail(FIC_E_INVALID, "fic_rx_start: the program has started already");
  fic_stack_host_on();                                   /* STACK-MSG: the host's thread, until fic_rx_stop */
  if (k != NULL) fic_rx_k = *k;
  if (e != NULL && *e != 0) fic_rx_href_set(e, strlen(e));
  else if (href != NULL && hn != 0) fic_rx_href_set(href, hn);
  else fic_rx_href_set("http://localhost/", 17);
#ifdef FIC_LOOP_H
  FIC_POST_INIT();
  FIC_RX_WAKE_ON();
  fic_rx_wake = 1;
#endif
  return fic_rx_done(fic_wasm_start(flags, n, given));
}

double fic_rx_tick(void) {
  if (FIC_RX_HELD("fic_rx_tick")) return -2;
  return fic_rx_done_at(fic_wasm_tick(), 1);
}

double fic_rx_continue(void) {
  if (fic_rx_pk.on) { fic_rx_budget_end(); return -4; }  /* an idle source that was already queued: nothing to do */
#ifdef FIC_MT_WORKERS
  if (fic_mt_rx_head != NULL && !fic_wy_waiting()) {     /* T1c-4: the queued work has ended: the workers' items that waited for it */
    if (!fic_wasm_enter("fic_rx_continue: the program is not running")) return -2;
    fic_mt_rx_run();
    fic_wasm_leave();
    fflush(stdout);
    return fic_rx_done_at(fic_wasm_next(), 1);
  }
#endif
#ifdef FIC_SCHED_H
  return fic_rx_done_at(fic_wasm_continue(), 1);     /* GUI-R4f: the timers due at the clock run here (FIC_TIME) */
#else
  return fic_rx_done(fic_wasm_next());
#endif
}

double fic_rx_ready(int32_t id, int revents) {
  if (!fic_rx_ids_watch(id)) return fic_rx_ignored();     /* GUI-U1 */
  if (FIC_RX_HELD("fic_rx_ready")) return -2;
#ifdef FIC_LOOP_H
  if (!fic_wasm_enter("fic_rx_ready: the program is not running")) return -2;
  if (id == 0) fic_loop_drain();
  else {
    fic_loop_w *w = fic_loop_find((int)id);
    if (w != NULL) w->cb(w->fd, revents, w->env);
  }
  fic_wasm_leave();
  fflush(stdout);
#else
  (void)id; (void)revents;
#endif
  return fic_rx_done(fic_wasm_next());
}

/* GUI-R4e: the host thread work the program waits for: its pending asynchronous extern task tokens (fic_loop_holds of
   runtime/fic_loop.h; tokens marked fic_ffi_no_hold are not counted). A reactor call never waits for them (it never polls); under
   FIC_TIME the host keeps fic_loop.h's rule instead: while this is > 0 it neither ticks nor moves the clock, it waits for watch 0
   (fic_post's wake fd) and calls fic_rx_ready(0, ...) first. So a timer racing a host thread fires after the completion, as in the
   native program's own loop. 0 in a program without asynchronous extern tasks. */
int fic_rx_holds(void) {
#ifdef FIC_MT_WORKERS
  int64_t n = (int64_t)fic_loop_holds + fic_mt_rx_busy();     /* T1c-4: and the busy workers (none under FIC_TIME) */
  return n > INT32_MAX ? INT32_MAX : (int)n;
#elif defined(FIC_LOOP_H)
  return fic_loop_holds > (size_t)INT32_MAX ? INT32_MAX : (int)fic_loop_holds;
#else
  return 0;
#endif
}

void fic_rx_set_now(double ms) {
#ifdef FIC_SCHED_H
  fic_clock_init();
  if (fic_clock_virtual == 1 && ms > fic_clock_vnow) fic_clock_vnow = ms;
#else
  (void)ms;
#endif
}

/* R4c: after fic_main's teardown (fic_wasm_stop), the state that teardown leaves behind goes back to its value at load, so the next
 * fic_rx_start runs a fresh instance of the program (as a reloaded page does). The teardown already empties and frees the effect
 * tables (managers, run queue, effect queue, timers, host bindings, Files, Browser.Events slots and live events, listener table,
 * waiting messages, misses, ports' subscribers and error text, the drawn node and titles, the ustring cache in counted programs);
 * left are the flags that refuse a second start, the id sequences the host sees (process ids, timer order, request order, decode
 * tickets), the clock, the yield settings and budget state, the counters, and this file's own state. fic_main's next fic_init
 * evaluates the top-level constants again. The memory allocator (slabs, free lists, the drop stack) is not program state: kept.
 * Present only in some programs, so each part is guarded by a macro of its header (the unguarded ones by one they define). */
static void fic_rx_reset(void) {
  fic_wasm_started = 0;
  fic_wasm_stopping = 0;
  fic_wasm_depth = 0;
#ifdef FIC_PORTS_API_H
  if (fic_wasm_flags != NULL) { fic_hv_release(fic_wasm_flags); fic_wasm_flags = NULL; }
  fic_wasm_app_rc = 0;
#endif
#ifdef FIC_TAG_JUNDEF                                    /* runtime/fic_ports.h */
  fic_app_started = 0;
#  ifdef FIC_SCHED_H
  fic_ports_stopped = 0;
#  endif
#endif
#ifdef FIC_SCHED_H
  memset(fic_mgrs, 0, sizeof fic_mgrs);                  /* fic_platform_teardown dropped their references and set fic_nmgr 0 */
  fic_nmgr = 0;
  fic_sched_guid = 0;
  fic_sched_working = 0;
  fic_fx_active = 0;
  fic_tm_seq = 0;
  fic_clock_virtual = -1; fic_clock_vnow = 0; fic_clock_base = 0;   /* read again: FIC_TIME starts at 0 */
  /* runtime/fic_wasm_yield.h (appended to every reactor unit with the scheduler) */
  free(fic_wy_acts); fic_wy_acts = NULL; fic_wy_a0 = fic_wy_na = fic_wy_capa = 0;
  fic_wy_ready = 0; fic_wy_max = 0; fic_wy_slice = 0; fic_wy_steps = 0; fic_wy_start = 0;
  fic_wy_spent = 0; fic_wy_hold_timers = 0; fic_wy_stopped = 0; fic_wy_unlimited = 0; fic_wy_fx_held = 0; fic_wy_in_fx = 0;
  fic_rx_bud_on = 0;                                     /* R5b */
#endif
#ifdef FIC_WH_PARKED                                     /* runtime/fic_wasm_host.h: the table is freed by fic_wasm_stop */
  fic_wh_n_started = fic_wh_n_completed = fic_wh_n_cancelled = fic_wh_n_ignored = 0;
#endif
#ifdef FIC_BX_TABLE_H                                    /* runtime/fic_browser.h, fic_bx_live.h: freed by fic_bx_teardown */
  fic_bx_seq = 0;
  fic_bx_n_listen = fic_bx_n_raf = fic_bx_n_events = fic_bx_n_more = 0;
#endif
#ifdef FIC_VDP_REDRAW                                    /* runtime/fic_vdom_diff.h */
  memset(fic_vdb_kinds, 0, sizeof fic_vdb_kinds);
  fic_vdb_lazy_hit = fic_vdb_lazy_miss = fic_vdb_moves = 0;
  fic_browser_frames = 0; fic_browser_sync = 0; fic_browser_drawing = 0; fic_browser_redraw = 0;
#endif
#ifdef FIC_VDEV_TICKETS                                  /* runtime/fic_vdom_event.h: the table is freed by fic_vdev_stop */
  fic_vdev_live = 0;
  fic_vdev_next_ticket = 0;
#endif
#if defined(FIC_PLATFORM_H) && defined(FIC_STATS)
  fic_model_steps = fic_model_inplace = fic_model_copied = fic_model_vcopy = fic_model_reuse_miss = 0;
  memset(fic_model_at, 0, sizeof fic_model_at);
#endif
#ifdef FIC_IO_H
#  ifndef fic_io_reset                                   /* runtime/fic_io.h defines it in an MT program, where fic_io_code is no variable */
#    define fic_io_reset() (fic_io_code = -1)
#  endif
  fic_io_reset();
#endif
#ifdef FIC_VECTOR_H
  fic_warn_copy_state = 0;
#endif
#ifdef FIC_UPPER_TAB_N                                   /* runtime/fic_ustring.h (with fic_case.h): a counted program released it */
#  ifndef FIC_RC
  fic_us_cs = NULL;                                      /* uncounted: the string may be gone, another may take its address */
#  endif
  fic_us_ci = fic_us_cb = 0;
#endif
#ifdef FIC_STATS
  fic_total_allocs = 0; fic_peak_live = fic_live_objects;
  fic_n_dup = fic_n_drop = fic_n_free_slow = fic_n_reuse_hit = fic_n_reuse_miss = 0;
  fic_n_inplace = fic_n_copied = fic_n_pap_steal = fic_n_clo_steal = fic_n_vcopy = 0;
#endif
  /* this file and fic_host_ids.c */
  fic_rx_n_unknown = 0;
  free(fic_rx_href); fic_rx_href = NULL; fic_rx_href_n = 0;
  free(fic_rx_pk.miss.p);
  memset(&fic_rx_pk, 0, sizeof fic_rx_pk);
  fic_rx_polling = 0;
#ifdef FIC_LOOP_H                                       /* runtime/fic_loop.h (GUI-R4e: async extern tasks, C FFI sources) */
  free(fic_rx_wids); fic_rx_wids = NULL; fic_rx_nwid = fic_rx_capwid = 0;
  fic_rx_wake = 0;
  if (fic_loop_nw == 0) fic_loop_next_id = 1;            /* the wake pipe (fic_post_fd) stays: fic_rx_start watches it again */
  fic_loop_holds = 0; fic_loop_waits = 0;
#endif
#ifdef FIC_CONC_H                                       /* runtime/fic_conc.h: its tables are freed by fic_conc_teardown */
  fic_conc_ids = 0; fic_conc_sweep_at = 64;
  fic_conc_n_spawned = fic_conc_n_sent = fic_conc_n_dropped = 0;
#endif
#ifdef FIC_MT_WORKERS                                   /* T1c-4: runtime/fic_mt_rx.h */
  fic_mt_conc_walks = fic_mt_conc_moved = fic_mt_conc_marked = 0;
  fic_mt_rx_reset();
#endif
}

/* For the author of a host (T1c-4 review N4): in a program with worker threads this call waits until every worker has ended the step it is
   in, however long. A process in a long pure computation, or in a blocking read, keeps the host's thread here as long */
int fic_rx_stop(void) {
  int rc;
#ifdef FIC_MT_WORKERS
  if (fic_wasm_started && !fic_wasm_stopping && fic_wasm_depth == 0) fic_mt_workers_stop();   /* T1c-4: joined before anything is dropped */
#endif
#ifdef FIC_SCHED_H
  fic_rx_unpark();                                       /* the manager stays queued: dropped with the queue */
  (void)fic_wasm_yield_drop();
#endif
  if (!fic_wasm_started || fic_wasm_stopping || fic_wasm_depth != 0) return fic_wasm_stop();   /* FIC_E_INVALID, nothing reset */
#ifdef FIC_PORTS_API_H
  if (fic_wasm_app_rc != FIC_OK) {                       /* the start failed (the flags): fic_main ended before init, so its teardown */
    fic_rx_unwatch_all();                                /* would drop a model never made; nothing ran: only the reset (the */
    fic_rx_reset();                                      /* top-level constants of that start stay allocated) */
    fic_stack_host_off();
    return 0;
  }
#endif
  fic_rx_ids_report();                                   /* GUI-U1: FIC_STATS */
  rc = fic_wasm_stop();
  fic_rx_unwatch_all();
  fic_rx_reset();                                        /* R4c: fic_rx_start may start the program again */
  fic_stack_host_off();
  return rc;
}

int fic_rx_error_code(void) { return fic_wasm_error_code(); }
const char *fic_rx_error(void) { return fic_wasm_error(); }
const char *fic_rx_ports(void) { return fic_wasm_ports(); }

#if defined(FIC_PORTS_API_H) && defined(FIC_SCHED_H)
/* GUI-R4g: a send in the nested window, as fic_wasm_send from inside an outgoing callback (E3 D12): the update runs at once, ahead of
   the work the stop left queued (the drain is marked working, so nothing is settled or drained here); that work, and what the
   update queued, waits for fic_rx_continue (-3), in Elm's order */
static double fic_rx_nested_send(int port, const char *json, size_t n, void **hs, size_t nh) {
  int rc, working = fic_sched_working;
  size_t k;
  if (!fic_wasm_started || port < 0 || port >= fic_nmgr || fic_mgrs[port].kind != FIC_MGR_PORT_IN) {
    for (k = 0; k < nh; k++) fic_hv_release((fic_hv)hs[k]);
    return fic_wasm_fail(FIC_E_NO_PORT, "fic_rx_send: no such incoming port");
  }
  fic_rx_nesting = 1;
  fic_wasm_depth++;
  fic_sched_working = 1;
  rc = nh == 0 ? fic_port_send_json(fic_mgrs[port].name, json, n) : fic_wasm_send_vectors(port, json, n, (fic_hv *)hs, nh);
  fic_sched_working = working;
  fic_wasm_depth--;
  fflush(stdout);
  if (rc != FIC_OK) return fic_wasm_fail(rc, fic_port_error());
  if (fic_rq_len != 0) fic_wy_stopped = 1;               /* the queued processes wait for fic_rx_continue */
  return fic_wasm_next();
}
#endif

double fic_rx_send(int port, const char *json, size_t n, const fic_rx_vec *att, size_t natt) {
#if defined(FIC_PORTS_API_H) && defined(FIC_SCHED_H)
  void **hs = NULL;
  size_t k;
  double r;
  if (!fic_rx_ids_port_in(port)) return fic_rx_ignored();   /* GUI-U1: before the attachments are read */
  if (FIC_RX_HELD("fic_rx_send")) return -2;
  if (natt != 0) {
    hs = (void **)calloc(natt, sizeof *hs);
    if (hs == NULL) abort();
    for (k = 0; k < natt; k++) {
      fic_hv h = att[k].elem <= 9 ? fic_wasm_vector_alloc((int)att[k].elem, (size_t)att[k].len) : NULL;
      if (h == NULL) {
        while (k > 0) fic_wasm_vector_free((fic_hv)hs[--k]);
        free(hs);
        return fic_wasm_fail(FIC_E_INVALID, "fic_rx_send: an attachment's element kind is not one of enum fic_el");
      }
      if (att[k].len != 0) memcpy(fic_wasm_vector_data(h), att[k].data, (size_t)att[k].len * FIC_RX_VEC_SIZE(att[k].elem));
      hs[k] = (void *)h;
    }
  }
  r = fic_rx_nest ? fic_rx_nested_send(port, json, n, hs, natt) : fic_wasm_send(port, json, n, hs, natt);
  free(hs);
  return fic_rx_done(r);
#else
  (void)port; (void)json; (void)n; (void)att; (void)natt;
  return fic_rx_ignored();                                    /* GUI-U1: no incoming port was issued */
#endif
}

double fic_rx_check(int port, const char *json, size_t n) {
  if (!fic_rx_ids_port_in(port)) { fic_rx_n_unknown++; return 0; }   /* GUI-U1: its send is ignored too */
#if defined(FIC_PORTS_API_H) && defined(FIC_SCHED_H)
  return fic_wasm_check(port, json, n);
#else
  (void)json; (void)n;
  return 0;
#endif
}

double fic_rx_complete(int32_t token, int ok, const char *p, size_t n) {
  if (!fic_rx_ids_host(token, 0)) return fic_rx_ignored();  /* GUI-U1 */
  if (FIC_RX_HELD("fic_rx_complete")) return -2;
  return fic_rx_done(fic_wasm_complete(token, ok, p, n));
}

double fic_rx_http_done(int32_t token, const char *p, size_t n) {
  if (!fic_rx_ids_host(token, 1)) return fic_rx_ignored();  /* GUI-U1 (also without the feature: nothing was issued) */
#ifdef FIC_BIND_HTTP
  if (FIC_RX_HELD("fic_rx_http_done")) return -2;
  return fic_rx_done(fic_wasm_http_done(token, p, n));
#else
  (void)p; (void)n;
  return fic_rx_ignored();
#endif
}

double fic_rx_http_progress(int32_t token, const char *p, size_t n) {
  if (!fic_rx_ids_host(token, 1)) return fic_rx_ignored();  /* GUI-U1 (also without the feature: nothing was issued) */
#ifdef FIC_BIND_HTTP
  if (FIC_RX_HELD("fic_rx_http_progress")) return -2;
  return fic_rx_done(fic_wasm_http_progress(token, p, n));
#else
  (void)p; (void)n;
  return fic_rx_ignored();
#endif
}

double fic_rx_file_done(int32_t token, const char *p, size_t n) {
  if (!fic_rx_ids_host(token, 2)) return fic_rx_ignored();  /* GUI-U1 (also without the feature: nothing was issued) */
#ifdef FIC_FILE_H
  if (FIC_RX_HELD("fic_rx_file_done")) return -2;
  return fic_rx_done(fic_wasm_file_done(token, p, n));
#else
  (void)p; (void)n;
  return fic_rx_ignored();
#endif
}

#ifdef FIC_VDEV_FACT
int fic_rx_dom_kind(void) { return fic_wasm_dom_kind(); }
void fic_rx_dom_root(const uint8_t *p, size_t n) { fic_wasm_dom_root(p, n); }
int fic_rx_event_decode(uint32_t hid, const char *json, size_t n) {
  if (!fic_rx_ids_handler(hid)) { fic_rx_n_unknown++; return 0; }   /* GUI-U1: as an unknown handler always did, now counted */
  return fic_wasm_event_decode(hid, json, n);
}
const char *fic_rx_event_misses(void) { return fic_wasm_event_misses(); }
double fic_rx_event_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync) {
  if (!fic_rx_ids_ticket(ticket)) return fic_rx_ignored();  /* GUI-U1: the chains are not read */
  if (FIC_RX_HELD("fic_rx_event_send")) return -2;
  return fic_rx_done(fic_wasm_event_send(ticket, chains, nc, sync));
}
void fic_rx_event_drop(uint32_t ticket) {
  if (!fic_rx_ids_ticket(ticket)) { fic_rx_n_unknown++; return; }   /* GUI-U1 */
  fic_wasm_event_drop(ticket);
}
void fic_rx_event_release(uint32_t id) {
  if (!fic_rx_ids_event(id)) { fic_rx_n_unknown++; return; }        /* GUI-U1 */
  fic_wasm_event_release(id);
}
double fic_rx_frame(void) {
  if (FIC_RX_HELD("fic_rx_frame")) return -2;
  return fic_rx_done(fic_wasm_frame());
}
double fic_rx_url_change(const char *href, size_t n) {
  if (FIC_RX_HELD("fic_rx_url_change")) return -2;
  if (href != NULL) fic_rx_href_set(href, n);
  return fic_rx_done(fic_wasm_url_change());
}
double fic_rx_url_request(const char *href, size_t n) {
  if (FIC_RX_HELD("fic_rx_url_request")) return -2;
  return fic_rx_done(fic_wasm_url_request(href, n));
}
#else
int fic_rx_dom_kind(void) { return -1; }
void fic_rx_dom_root(const uint8_t *p, size_t n) { (void)p; (void)n; }
int fic_rx_event_decode(uint32_t hid, const char *json, size_t n) { (void)hid; (void)json; (void)n; fic_rx_n_unknown++; return 0; }
const char *fic_rx_event_misses(void) { return "[]"; }
double fic_rx_event_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync) {
  (void)ticket; (void)chains; (void)nc; (void)sync;
  return fic_rx_ignored();                                  /* GUI-U1: no ticket was issued */
}
void fic_rx_event_drop(uint32_t ticket) { (void)ticket; fic_rx_n_unknown++; }
void fic_rx_event_release(uint32_t id) { (void)id; fic_rx_n_unknown++; }
double fic_rx_frame(void) { return fic_wasm_fail(FIC_E_INVALID, "fic_rx_frame: the program has no view"); }
double fic_rx_url_change(const char *href, size_t n) {
  (void)href; (void)n;
  return fic_wasm_fail(FIC_E_INVALID, "fic_rx_url_change: the program has no view");
}
double fic_rx_url_request(const char *href, size_t n) {
  (void)href; (void)n;
  return fic_wasm_fail(FIC_E_INVALID, "fic_rx_url_request: the program has no view");
}
#endif

#ifdef FIC_BX_TABLE_H
double fic_rx_global_event(int32_t token, int32_t id, const char *json, size_t n) {
  if (!fic_rx_ids_bx(token, FIC_BIND_BX_ON)) { fic_host_dom_end(id); return fic_rx_ignored(); }   /* GUI-U1: the host's id ends */
  if (FIC_RX_HELD("fic_rx_global_event")) return -2;
  return fic_rx_done(fic_wasm_global_event(token, id, json, n));
}
double fic_rx_dom_done(int32_t token, int ok, const char *p, size_t n) {
  if (!fic_rx_ids_bx(token, FIC_BIND_BX_DOM)) return fic_rx_ignored();   /* GUI-U1 */
  if (FIC_RX_HELD("fic_rx_dom_done")) return -2;
  return fic_rx_done(fic_wasm_dom_done(token, ok, p, n));
}
double fic_rx_raf(int32_t token, double time) {
  if (!fic_rx_ids_bx(token, FIC_BIND_BX_RAF)) return fic_rx_ignored();   /* GUI-U1 */
  if (FIC_RX_HELD("fic_rx_raf")) return -2;
  return fic_rx_done(fic_wasm_raf(token, time));
}
/* the grown snapshot of the parked decode's event (NULL or n 0: nothing new): the receive runs again */
double fic_rx_dom_more(int32_t id, const char *json, size_t n) {
  int k;
  if (!fic_rx_pk.on || id != fic_rx_pk.id) return fic_rx_ignored();   /* late or unknown: ignored (GUI-U1: counted) */
  k = fic_bx_live_by_id(id);
  if (json != NULL && n != 0 && k >= 0 && fic_rx_pk.rounds < 64) {
    fic_ref text = fic_str_new(json, (int64_t)n), nv = fic_json_parse(text);
    FIC_RC_DROP(text);
    if (nv != NULL) {
      FIC_RC_DROP(fic_bx_lv[k].cur);
      fic_bx_lv[k].cur = nv;
      fic_bx_n_more++;
    } else fic_rx_pk.nomore = id;
  } else fic_rx_pk.nomore = id;
  fic_rx_unpark();
  if (!fic_wasm_enter("fic_rx_dom_more: the program is not running")) return -2;
  fic_wy_stopped = 0;
  fic_sched_enqueue(NULL);
  fic_wasm_leave();
  fflush(stdout);
  return fic_rx_done(fic_wasm_next());
}
#else
static double fic_rx_no_globals(const char *what) { (void)what; return fic_rx_ignored(); }   /* GUI-U1: no token was issued */
double fic_rx_global_event(int32_t token, int32_t id, const char *json, size_t n) {
  (void)token; (void)id; (void)json; (void)n;
  return fic_rx_no_globals("fic_rx_global_event: the program has no Browser.Events listener");
}
double fic_rx_dom_done(int32_t token, int ok, const char *p, size_t n) {
  (void)token; (void)ok; (void)p; (void)n;
  return fic_rx_no_globals("fic_rx_dom_done: the program has no Browser.Dom call");
}
double fic_rx_raf(int32_t token, double time) {
  (void)token; (void)time;
  return fic_rx_no_globals("fic_rx_raf: the program has no animation frame request");
}
double fic_rx_dom_more(int32_t id, const char *json, size_t n) {
  (void)id; (void)json; (void)n;
  return fic_rx_ignored();
}
#endif
