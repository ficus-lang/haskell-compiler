/* fmn_host_rx.c -- R4a: the end of a native reactor unit (runtime/fmn_host.h, runtime/fmn_host_pre.h): the WASM imports defined by
 * the host's hooks, and the exports fmn_rx_* over the reactor's fmn_wasm_* (gui-host docs/GUI-D-DESIGN.md section 1).
 *
 * Async dom_more (park and rerun). A Browser.Events decoder runs in the manager's onSelfMsg (Firmiana.Mono.BrowserFx: decodeEvent is
 * runtime/fmn_browser.h fmn_bx_decode), which is pure. In WASM a miss asks the page synchronously (dom_more) and decodes again. Here
 * the miss is recorded and answered "nothing new" at once, so the decoders of that onSelfMsg finish on the snapshot they have and
 * all their misses are collected (one round trip for every subscription of the event). When the receive returns, its result (a task
 * not yet run) is dropped, the mail goes back to the front of the manager's mailbox, the manager waits at the head of the run queue,
 * the drain stops (fmn_rx_yield_go), the dom_more hook gets the misses and the call returns -4. fmn_rx_dom_more grows the live
 * event's snapshot (fmn_bx_lv[k].cur, as the WASM path does) and resumes the drain: the receive runs again from the start, so the
 * value equals Elm's single run. While parked nothing else may step (the host holds its calls): Elm's order is the WASM order. A
 * "nothing new" answer (or 64 rounds) lets that event's decoders fail on their misses, as WASM's -1 does.
 *
 * Sync decodes during a slice (rev 523 item 5): the drain's budget check calls the decode_poll hook at every step.
 * Watches: the fds of runtime/fmn_loop.h (fmn_loop_watch) are reported to the host after every call; fmn_post's wake fd is id 0.
 * R6: the location is the start href; nav_href answers from it; pushUrl and replaceUrl resolve against it. */
#undef fmn_wasm_yield_go
#undef FMN_RXG_
#undef FMN_RXG_void
#undef fmn_sched_receive
#undef FMN_RXR_fmn_proc
#undef FMN_RXR_p
#undef fmn_wasm_out
#undef fmn_wasm_bind_async
#undef FMN_RXB_void
#undef FMN_RXB_p
#undef FMN_RXB_q

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static fmn_rx_hooks fmn_rx_k;                   /* the host's hooks (a copy) */
#define FMN_RX_HOOK(name, args) do { if (fmn_rx_k.name != NULL) fmn_rx_k.name args; } while (0)

#ifdef FMN_SCHED_H
/* T1c-4: the bindings that wait. On a worker the host's table and hooks are out of reach: every binding but a sleep is posted to the
   program thread, where it comes here again (runtime/fmn_mt_work.h); the cancel of a posted one too */
static void fmn_rx_bind_async(void *p, void *b) {
#ifdef FMN_MT_WORKERS
  if (fmn_mt_bind_hook(p, b)) return;
#endif
  fmn_wasm_bind_async_wasm(p, b);
}
#endif

/* ---- R6: the location ---- */

static char *fmn_rx_href;
static size_t fmn_rx_href_n;

static void fmn_rx_href_set(const char *p, size_t n) {
  char *q = (char *)malloc(n + 1);
  if (q == NULL) fmn_oom();
  memcpy(q, p, n); q[n] = 0;
  free(fmn_rx_href); fmn_rx_href = q; fmn_rx_href_n = n;
}

typedef struct { const char *s; size_t n; int has; } fmn_rx_part;
typedef struct { fmn_rx_part scheme, auth, path, query, frag; } fmn_rx_url;

/* RFC 3986 appendix B */
static void fmn_rx_url_parse(const char *u, size_t n, fmn_rx_url *r) {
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
static void fmn_rx_dots(fmn_sb *out, const char *p, size_t n) {
  char *in = (char *)malloc(n + 1), *o = (char *)malloc(n + 1);
  size_t a = 0, on = 0;
  if (in == NULL || o == NULL) fmn_oom();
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
  fmn_sb_putn(out, o, (int64_t)on);
  free(in); free(o);
}

static int fmn_rx_special(const fmn_rx_part *s) {         /* the URL standard's special schemes: an empty path is "/" */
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
static void fmn_rx_href_go(const char *u, size_t n) {
  fmn_rx_url b, r;
  const fmn_rx_part *scheme, *auth, *query;
  fmn_sb t, path;
  fmn_rx_url_parse(fmn_rx_href, fmn_rx_href_n, &b);
  fmn_rx_url_parse(u, n, &r);
  fmn_sb_init(&t); fmn_sb_init(&path);
  if (r.scheme.has) { scheme = &r.scheme; auth = &r.auth; fmn_rx_dots(&path, r.path.s, r.path.n); query = &r.query; }
  else {
    scheme = &b.scheme;
    if (r.auth.has) { auth = &r.auth; fmn_rx_dots(&path, r.path.s, r.path.n); query = &r.query; }
    else {
      auth = &b.auth;
      if (r.path.n == 0) { fmn_sb_putn(&path, b.path.s, (int64_t)b.path.n); query = r.query.has ? &r.query : &b.query; }
      else {
        if (r.path.s[0] == '/') fmn_rx_dots(&path, r.path.s, r.path.n);
        else {                                             /* 5.2.3: merge */
          fmn_sb m;
          size_t keep = b.path.n;
          fmn_sb_init(&m);
          if (b.auth.has && b.path.n == 0) fmn_sb_puts(&m, "/");
          else { while (keep > 0 && b.path.s[keep - 1] != '/') keep--; fmn_sb_putn(&m, b.path.s, (int64_t)keep); }
          fmn_sb_putn(&m, r.path.s, (int64_t)r.path.n);
          fmn_rx_dots(&path, m.p, (size_t)m.n);
          free(m.p);
        }
        query = &r.query;
      }
    }
  }
  if (scheme->has) { fmn_sb_putn(&t, scheme->s, (int64_t)scheme->n); fmn_sb_puts(&t, ":"); }
  if (auth->has) { fmn_sb_puts(&t, "//"); fmn_sb_putn(&t, auth->s, (int64_t)auth->n); }
  if (path.n == 0 && auth->has && scheme->has && fmn_rx_special(scheme)) fmn_sb_puts(&t, "/");
  else fmn_sb_putn(&t, path.p, path.n);
  if (query->has) { fmn_sb_puts(&t, "?"); fmn_sb_putn(&t, query->s, (int64_t)query->n); }
  if (r.frag.has) { fmn_sb_puts(&t, "#"); fmn_sb_putn(&t, r.frag.s, (int64_t)r.frag.n); }
  fmn_rx_href_set(t.p != NULL ? t.p : "", (size_t)t.n);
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
  fmn_sb miss;               /* the misses, merged: "[...],[...]" */
  fmn_ref proc;              /* the parked manager (a count; it also waits at the head of the run queue) */
  fmn_ref mhead;             /* its mailbox while parked: the mail of the receive first */
  fmn_hdr *mtail;
} fmn_rx_pk;
static FMN_UNUSED int fmn_rx_polling;

#ifdef FMN_SCHED_H
static void fmn_rx_rq_front(fmn_ref p) {                 /* p (a count) at the head of the run queue */
  fmn_rq_push(p);                                        /* grows the ring when it is full; p is at its back */
  fmn_rq_len--;
  fmn_rq_head = (fmn_rq_head + fmn_rq_cap - 1) % fmn_rq_cap;
  fmn_rq[fmn_rq_head] = p;
  fmn_rq_len++;
}

static fmn_ref fmn_rx_receive(fmn_proc *p, fmn_task_recv *r, fmn_mail *m) {
  fmn_ref res;
  int was = fmn_rx_pk.armed;
#ifdef FMN_MT_WORKERS
  if (fmn_mt_self != 0) return fmn_sched_receive_real(p, r, m);     /* T1c-4: a worker has no event to decode: a process's mail */
#endif
  if (m->kind != FMN_MAIL_SELF) return fmn_sched_receive_real(p, r, m);
  fmn_rx_pk.armed = 1; fmn_rx_pk.asked = 0;
  if (fmn_rx_pk.miss.p == NULL) fmn_sb_init(&fmn_rx_pk.miss);   /* (a buffer of capacity 0 cannot grow) */
  fmn_rx_pk.miss.n = 0;
  res = fmn_sched_receive_real(p, r, m);
  fmn_rx_pk.armed = was;
  if (!fmn_rx_pk.asked) { fmn_rx_pk.rounds = 0; fmn_rx_pk.nomore = 0; return res; }
  FMN_RC_DROP(res);                                      /* the task of onSelfMsg, not run: a pure value */
  FMN_RC_DUP(&m->h);                                     /* fmn_sched_step drops the mail and the receive task once each */
  FMN_RC_DUP((fmn_ref)r);
  FMN_RC_DROP(m->next);
  m->next = p->mbox;                                     /* the mails after it (the mailbox's count passes to the mail) */
  fmn_rx_pk.mhead = &m->h;
  fmn_rx_pk.mtail = p->mtail != NULL ? p->mtail : &m->h;
  p->mbox = fmn_none(); p->mtail = NULL;                 /* empty while parked: the step ends at the receive */
  FMN_RC_DUP(&p->h); FMN_RC_DUP(&p->h);
  fmn_rx_pk.proc = &p->h;
  fmn_rx_rq_front(&p->h);
  fmn_rx_pk.on = 1;
  fmn_rx_pk.rounds++;
  fmn_wy_stopped = 1;                                    /* work waits: the runtime's loops defer behind it */
  {
    fmn_sb q;
    fmn_sb_init(&q);
    fmn_sb_puts(&q, "[");
    fmn_sb_putn(&q, fmn_rx_pk.miss.p, fmn_rx_pk.miss.n);
    fmn_sb_puts(&q, "]");
    FMN_RX_HOOK(dom_more, (fmn_rx_k.h, fmn_rx_pk.id, q.p, (size_t)q.n));
    free(q.p);
  }
  return (fmn_ref)r;                                     /* the process waits in its receive */
}

/* the mailbox back, the parked count dropped (the process stays at the head of the queue) */
static void fmn_rx_unpark(void) {
  fmn_proc *p = (fmn_proc *)fmn_rx_pk.proc;
  if (!fmn_rx_pk.on) return;
  if (p->mbox == FMN_NONE) { FMN_RC_DROP(p->mbox); p->mbox = fmn_rx_pk.mhead; p->mtail = fmn_rx_pk.mtail; }
  else {                                                 /* mails sent while parked go after the kept ones */
    fmn_mail *t = (fmn_mail *)fmn_rx_pk.mtail;
    FMN_RC_DROP(t->next);
    t->next = p->mbox;
    p->mbox = fmn_rx_pk.mhead;
  }
  fmn_rx_pk.on = 0;
  fmn_rx_pk.proc = NULL; fmn_rx_pk.mhead = NULL; fmn_rx_pk.mtail = NULL;
  FMN_RC_DROP(&p->h);
}
#endif

/* the drain's check before every step (WasmYield's `fmn_wasm_yield_go()`) */
/* GUI-R4g: fmn_rx_out_yield (inside the port_out hook) ends the call at the next yield check, right after that port's delivery
   (fmn_wy_spent: -3 when work is left), and opens the nested window: the host's fmn_rx_send calls before any other call that runs
   the program run as Elm's send from inside a subscriber (fmn_rx_nested_send) */
static int fmn_rx_in_out;              /* inside the port_out hook */
static int fmn_rx_nest;                /* the nested window is open */
void fmn_rx_out_yield(void) {
#ifdef FMN_SCHED_H
  if (fmn_rx_in_out == 0) return;      /* only from inside the port_out hook */
  fmn_wy_spent = 1;
  fmn_wy_hold_timers = 1;              /* GUI-R4f2: no other timer before the subscriber's sends (GuiPorts outs[42]) */
  fmn_rx_nest = 2;                     /* opened by this call: fmn_rx_done keeps it */
#endif
}
static int fmn_rx_nesting;             /* a nested send runs */

static int fmn_rx_yield_go(void) {
#ifdef FMN_SCHED_H
  if (fmn_rx_pk.on) { fmn_wy_stopped = 1; return 0; }
  if (fmn_rx_k.decode_poll != NULL && !fmn_rx_polling) {
    fmn_rx_polling = 1;
    fmn_rx_k.decode_poll(fmn_rx_k.h);
    fmn_rx_polling = 0;
  }
  return fmn_wasm_yield_go_wasm();
#else
  return 1;
#endif
}

/* ---- the watched fds (runtime/fmn_loop.h) ---- */

#ifdef FMN_LOOP_H
static int32_t *fmn_rx_wids;
static size_t fmn_rx_nwid, fmn_rx_capwid;
static int fmn_rx_wake;
#ifdef _WIN32                                  /* WIN-B (RW1): unwatch names the handle and its kind too */
typedef struct { intptr_t handle; int kind; } fmn_rx_wh;
static fmn_rx_wh *fmn_rx_whs;                  /* beside fmn_rx_wids */
#define FMN_RX_UNWATCH(i) FMN_RX_HOOK(unwatch, (fmn_rx_k.h, fmn_rx_whs[i].handle, fmn_rx_whs[i].kind, fmn_rx_wids[i]))
#define FMN_RX_WAKE_ON() FMN_RX_HOOK(watch, (fmn_rx_k.h, (intptr_t)fmn_post_ev, FMN_WATCH_HANDLE, POLLIN, 0))
#define FMN_RX_WAKE_OFF() FMN_RX_HOOK(unwatch, (fmn_rx_k.h, (intptr_t)fmn_post_ev, FMN_WATCH_HANDLE, 0))
#else
#define FMN_RX_UNWATCH(i) FMN_RX_HOOK(unwatch, (fmn_rx_k.h, fmn_rx_wids[i]))
#define FMN_RX_WAKE_ON() FMN_RX_HOOK(watch, (fmn_rx_k.h, fmn_post_fd[0], POLLIN, 0))
#define FMN_RX_WAKE_OFF() FMN_RX_HOOK(unwatch, (fmn_rx_k.h, 0))
#endif

/* the unwatches first, then the watches: fmn_host.h promises it (a closed handle's number can be a new one's) */
static void fmn_rx_sync_watches(void) {
  size_t i, j;
  for (i = 0; i < fmn_rx_nwid;) {
    if (fmn_loop_find(fmn_rx_wids[i]) == NULL) {
      FMN_RX_UNWATCH(i);
      fmn_rx_wids[i] = fmn_rx_wids[--fmn_rx_nwid];
#ifdef _WIN32
      fmn_rx_whs[i] = fmn_rx_whs[fmn_rx_nwid];
#endif
    } else i++;
  }
  for (j = 0; j < fmn_loop_nw; j++) {
    int32_t id = (int32_t)fmn_loop_ws[j].id;
    for (i = 0; i < fmn_rx_nwid && fmn_rx_wids[i] != id; i++) {}
    if (i < fmn_rx_nwid) continue;
    if (fmn_rx_nwid == fmn_rx_capwid) {
      size_t cap = fmn_rx_capwid == 0 ? 8 : 2 * fmn_rx_capwid;
      int32_t *t = (int32_t *)realloc(fmn_rx_wids, cap * sizeof *t);
      if (t == NULL) fmn_oom();
      fmn_rx_wids = t; fmn_rx_capwid = cap;
#ifdef _WIN32
      fmn_rx_whs = (fmn_rx_wh *)realloc(fmn_rx_whs, cap * sizeof *fmn_rx_whs);
      if (fmn_rx_whs == NULL) fmn_oom();
#endif
    }
    fmn_rx_wids[fmn_rx_nwid++] = id;
#ifdef _WIN32
    fmn_rx_whs[fmn_rx_nwid - 1].handle = fmn_loop_ws[j].fd; fmn_rx_whs[fmn_rx_nwid - 1].kind = fmn_loop_ws[j].kind;
    FMN_RX_HOOK(watch, (fmn_rx_k.h, fmn_loop_ws[j].fd, fmn_loop_ws[j].kind, fmn_loop_ws[j].events, id));
#else
    FMN_RX_HOOK(watch, (fmn_rx_k.h, fmn_loop_ws[j].fd, fmn_loop_ws[j].events, id));
#endif
  }
}
static void fmn_rx_unwatch_all(void) {
  size_t i;
  for (i = 0; i < fmn_rx_nwid; i++) FMN_RX_UNWATCH(i);
  fmn_rx_nwid = 0;
  if (fmn_rx_wake) { FMN_RX_WAKE_OFF(); fmn_rx_wake = 0; }
}
#else
static void fmn_rx_sync_watches(void) { }
static void fmn_rx_unwatch_all(void) { }
#endif

/* ---- the imports ---- */

#ifdef FMN_PORTS_API_H
/* W3 attachments with native pointers: the raw vectors of v in fmn_wasm_json_out's order (pre-order, items in order) */
static void fmn_rx_vec_put(fmn_rx_vec **a, size_t *na, size_t *cap, fmn_ref v) {
  enum fmn_el elem;
  size_t n;
  const void *p = fmn_hv_vector(v, &elem, &n);
  if (*na == *cap) {
    *cap = *cap != 0 ? 2 * *cap : 8;
    *a = (fmn_rx_vec *)realloc(*a, *cap * sizeof **a);
    if (*a == NULL) fmn_oom();
  }
  (*a)[*na].elem = (uint32_t)elem; (*a)[*na].len = (uint32_t)n; (*a)[*na].data = p;
  (*na)++;
}
static void fmn_wasm_out(void *env, fmn_hv v) {
  size_t n, na = 0, cap = 0;
  fmn_rx_vec *a = NULL;
  struct fmn_wasm_atts t = { NULL, 0, 0 };
  char *j = fmn_wasm_json_out(v, &n, &t);                /* the text; t's words are WASM's (32 bit pointers): unused */
  if (t.n != 0) {
    fmn_pv_stack s = { NULL, 0, 0 };
    if (v->tag == FMN_TAG_HV_VEC) fmn_rx_vec_put(&a, &na, &cap, v);
    else if (fmn_pv_is_container(v)) fmn_pv_push(&s, v, fmn_pv_len(v));
    while (s.n > 0) {
      fmn_pv_frame *f = &s.f[s.n - 1];
      fmn_ref c;
      if (f->i >= f->n) { s.n--; continue; }
      c = fmn_pv_item(f->c, f->i++);
      if (c->tag == FMN_TAG_HV_VEC) fmn_rx_vec_put(&a, &na, &cap, c);
      else if (fmn_pv_is_container(c)) fmn_pv_push(&s, c, fmn_pv_len(c));
    }
    free(s.f);
  }
  fflush(stdout);                                        /* Debug.log text before the port message */
  fmn_rx_in_out++;
  FMN_RX_HOOK(port_out, (fmn_rx_k.h, (int)(intptr_t)env, j, n, a, na));
  fmn_rx_in_out--;
  free(a); free(j); free(t.a);
}
#endif
/* the WASM subscriber's import (unused natively: fmn_wasm_out above replaces its caller) */
void fmn_host_port_out(int port, const char *p, size_t n, const uint32_t *att, size_t natt) {
  (void)att;
  if (natt != 0) abort();
  FMN_RX_HOOK(port_out, (fmn_rx_k.h, port, p, n, NULL, 0));
}

#ifdef FMN_SCHED_H
void fmn_host_start(const char *kind, size_t klen, const char *req, size_t rlen, int32_t token) {
  FMN_RX_HOOK(host_start, (fmn_rx_k.h, kind, klen, req, rlen, token));
}
void fmn_host_cancel(int32_t token) { FMN_RX_HOOK(host_cancel, (fmn_rx_k.h, token)); }
#endif
#ifdef FMN_BIND_HTTP
void fmn_http_start(const char *req, size_t n, int32_t token) { FMN_RX_HOOK(http_start, (fmn_rx_k.h, req, n, token)); }
#endif
#ifdef FMN_FILE_H
void fmn_wf_import_hold(int32_t file) { FMN_RX_HOOK(file_hold, (fmn_rx_k.h, file)); }
void fmn_wf_import_release(int32_t file) { FMN_RX_HOOK(file_release, (fmn_rx_k.h, file)); }
void fmn_wf_import_read(int32_t op, int32_t file, int32_t token) { FMN_RX_HOOK(file_read, (fmn_rx_k.h, op, file, token)); }
void fmn_wf_import_select(int32_t multiple, const char *accept, size_t n, int32_t token) {
  FMN_RX_HOOK(file_select, (fmn_rx_k.h, multiple, accept, n, token));
}
void fmn_wf_import_download(const char *what, size_t wn, const char *p, size_t n) {
  FMN_RX_HOOK(file_download, (fmn_rx_k.h, what, wn, p, n));
}
#endif

/* WEB-misc's host_zone (Firmiana.Mono.WebMisc.patchZone): the program's own zone, as the native target reads it (fmn_sched.h's
   fmn_zone_offset and fmn_zone_name); the name's length, its first cap bytes at buf */
int fmn_host_zone(int32_t *offset, char *buf, int cap) {
  const char *tz = getenv("TZ");
  char lk[256];
  const char *name = "";
  size_t n;
#ifdef FMN_SCHED_H
  time_t t = (time_t)(fmn_time_now_ms() / 1000);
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
#ifdef _WIN32                                               /* WIN-C (fmn_win_zone.h) */
  { int64_t m; if (tz != NULL && fmn_win_zone_at(tz, (double)t * 1000, &m)) *offset = (int32_t)m; }
#endif
  if (tz != NULL && *tz != 0 && strchr(tz, ',') == NULL) name = tz;
#ifdef _WIN32
  else if (fmn_win_zone_name(lk, (int)sizeof lk)) name = strcmp(lk, "Etc/UTC") == 0 ? "UTC" : lk;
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

#ifdef FMN_VDEV_FACT
void fmn_host_dom_patch(const uint8_t *p, size_t n) { FMN_RX_HOOK(dom_patch, (fmn_rx_k.h, p, n)); }
void fmn_host_dom_step(int bits) { FMN_RX_HOOK(dom_step, (fmn_rx_k.h, bits)); }
void fmn_host_dom_title(const char *p, size_t n) { FMN_RX_HOOK(dom_title, (fmn_rx_k.h, p, n)); }
/* R6: location.href, from the start href and the program's own navigation */
int32_t fmn_host_nav_href(char *buf, size_t cap) {
  if (fmn_rx_href == NULL) fmn_rx_href_set("http://localhost/", 17);
  if (fmn_rx_href_n <= cap) memcpy(buf, fmn_rx_href, fmn_rx_href_n);
  return (int32_t)fmn_rx_href_n;
}
#endif
#ifdef FMN_BX_TABLE_H
void fmn_host_dom_listen(int target, const char *name, size_t n, int32_t token) {
  FMN_RX_HOOK(dom_listen, (fmn_rx_k.h, target, name, n, token));
}
void fmn_host_dom_unlisten(int32_t token) { FMN_RX_HOOK(dom_unlisten, (fmn_rx_k.h, token)); }
void fmn_host_dom_raf(int32_t token) { FMN_RX_HOOK(dom_raf, (fmn_rx_k.h, token)); }
void fmn_host_dom_raf_cancel(int32_t token) { FMN_RX_HOOK(dom_raf_cancel, (fmn_rx_k.h, token)); }
void fmn_host_dom_call(const char *p, size_t n, int32_t token) { FMN_RX_HOOK(dom_call, (fmn_rx_k.h, p, n, token)); }
void fmn_host_dom_end(int32_t id) { FMN_RX_HOOK(dom_end, (fmn_rx_k.h, id)); }
/* pushUrl and replaceUrl change the location here, before the program reads it (Elm's key() follows at once) */
void fmn_host_nav(int op, const char *url, size_t n) {
  if (op == 0 || op == 1) {
    if (fmn_rx_href == NULL) fmn_rx_href_set("http://localhost/", 17);
    fmn_rx_href_go(url, n);
  }
  FMN_RX_HOOK(nav, (fmn_rx_k.h, op, url, n));
}
/* a decoder's misses (JSON [[...], ...]): recorded for the park (fmn_rx_receive); the decode goes on with what it has */
int32_t fmn_host_dom_more(int32_t id, const char *miss, size_t n, char **out) {
  *out = NULL;
  if (!fmn_rx_pk.armed || id == 0 || id == fmn_rx_pk.nomore) return -1;
  if (fmn_rx_pk.asked && id != fmn_rx_pk.id) return -1;  /* another event: the next round asks for it */
  if (n > 2 && miss[0] == '[' && miss[n - 1] == ']') {
    if (fmn_rx_pk.miss.n != 0) fmn_sb_puts(&fmn_rx_pk.miss, ",");
    fmn_sb_putn(&fmn_rx_pk.miss, miss + 1, (int64_t)(n - 2));
  }
  fmn_rx_pk.asked = 1;
  fmn_rx_pk.id = id;
  return -1;
}
#endif

/* ---- R5b: the budget of one call (fmn_rx_budget) ---- */

static int fmn_rx_bud_on;                       /* fmn_wy_max and fmn_wy_slice hold the budget's values until the call ends */
static long fmn_rx_bud_max;
static double fmn_rx_bud_slice;

static void fmn_rx_budget_end(void) {
#ifdef FMN_SCHED_H
  if (!fmn_rx_bud_on) return;
  fmn_rx_bud_on = 0;
  fmn_wy_max = fmn_rx_bud_max;
  fmn_wy_slice = fmn_rx_bud_slice;
#endif
}

/* the next call that runs the program gets a slice of ms instead of FMN_WASM_SLICE_MS (FMN_TIME: the step count scaled to it;
   FMN_WASM_YIELD_STEPS, a test's forced count, stays; with yielding off nothing changes); <= 0: the configured slice */
void fmn_rx_budget(double ms) {
#ifdef FMN_SCHED_H
  const char *s = getenv("FMN_WASM_YIELD_STEPS");
  fmn_rx_budget_end();
  if (!(ms > 0)) return;
  if (!fmn_wy_ready) fmn_wy_config();
  fmn_rx_bud_on = 1;
  fmn_rx_bud_max = fmn_wy_max;
  fmn_rx_bud_slice = fmn_wy_slice;
  if (s != NULL && *s != 0) return;
  if (fmn_wy_max > 0) {
    fmn_wy_max = (long)((double)fmn_wy_max * ms / FMN_WASM_SLICE_MS);
    if (fmn_wy_max < 1) fmn_wy_max = 1;
  } else if (fmn_wy_slice > 0) fmn_wy_slice = ms;
#else
  (void)ms;
#endif
}

/* ---- the exports ---- */

/* the result of a call that runs the program. R4d: under FMN_TIME a delay is the virtual one, the earliest deadline - now (the
   reactor's fmn_wasm_next says 0 there: the WASM player's convention, kept for the WASM pages). due: fmn_rx_tick and fmn_rx_continue */
static double fmn_rx_done_at(double r, int due) {
#ifdef FMN_SCHED_H
  /* GUI-R4f: under FMN_TIME, the timers already due at the clock (left by a tick whose drain stopped on its budget, or due when a
     slice ended) run here, at the same virtual instant, as Elm's setTimeout callbacks of one instant do; so a tick's or a
     continuation's result >= 0 is never a due timer (0 is not "answer with setTimeout(0)"). The tick has its own budget: -3 ends
     the loop (fmn_rx_continue goes on). GUI-R4f2: only in a tick or a continuation: inside an event, a send or any other call, a
     timer due at the clock runs after the call, as Elm's runs after the listener (the result 0: tick at this instant); and not
     after fmn_rx_out_yield: the due timers wait for the subscriber's sends (-3, then fmn_rx_continue runs them) */
  if (due) {
    while (fmn_rx_nest != 2 && r >= 0 && fmn_clock_virtual == 1 && !fmn_rx_pk.on && fmn_wasm_started && !fmn_wasm_stopping
           && fmn_wasm_depth == 0 && fmn_tm_len != 0 && fmn_tm[0].deadline <= fmn_clock_vnow)
      r = fmn_wasm_tick();
    if (fmn_rx_nest == 2 && r >= 0 && fmn_clock_virtual == 1 && !fmn_rx_pk.on && fmn_tm_len != 0
        && fmn_tm[0].deadline <= fmn_clock_vnow)
      r = -3;
  }
  fmn_wy_hold_timers = 0;
#endif
  fmn_rx_nest = fmn_rx_nest == 2 || (fmn_rx_nest == 1 && fmn_rx_nesting) ? 1 : 0;   /* GUI-R4g: any other call closes the window */
  fmn_rx_nesting = 0;
  fmn_rx_sync_watches();
  fmn_rx_budget_end();
  if (r == -2) return -2;
  if (fmn_rx_pk.on) return -4;
#ifdef FMN_MT_WORKERS
  if (fmn_mt_rx_head != NULL) return -3;                 /* T1c-4: items of the workers wait for fmn_rx_continue */
#endif
#ifdef FMN_SCHED_H
  if (r >= 0 && fmn_clock_virtual == 1 && fmn_tm_len != 0) {
    r = fmn_tm[0].deadline - fmn_loop_now();
    if (r < 0) r = 0;
  }
#endif
  return r;
}
static double fmn_rx_done(double r) { return fmn_rx_done_at(r, 0); }
static int fmn_rx_held(const char *what) {
  if (!fmn_rx_pk.on) return 0;
  fmn_rx_budget_end();
  fmn_wasm_fail(FMN_E_INVALID, what);
  return 1;
}
/* GUI-U1: an id, ticket or token the program did not issue (runtime/fmn_host_ids.c): counted, nothing else; the result of a call
   with nothing to do */
static double fmn_rx_ignored(void) {
  double r;
  fmn_rx_n_unknown++;
  if (fmn_rx_pk.on) return -4;                           /* no state changes: not the R4g window, the budget or the watches */
#ifdef FMN_MT_WORKERS
  if (fmn_mt_rx_head != NULL) return -3;                 /* as fmn_rx_done_at: items of the workers wait for fmn_rx_continue */
#endif
  r = fmn_wasm_next();
#ifdef FMN_SCHED_H
  if (r >= 0 && fmn_clock_virtual == 1 && fmn_tm_len != 0) {   /* R4d, as fmn_rx_done */
    r = fmn_tm[0].deadline - fmn_loop_now();
    if (r < 0) r = 0;
  }
#endif
  return r;
}

#define FMN_RX_HELD(name) fmn_rx_held(name ": called while a decode waits for fmn_rx_dom_more (-4): hold the call until then")

double fmn_rx_start(const fmn_rx_hooks *k, const char *flags, size_t n, int given, const char *href, size_t hn) {
  const char *e = getenv("FMN_LOCATION");
  if (fmn_wasm_started) return fmn_wasm_fail(FMN_E_INVALID, "fmn_rx_start: the program has started already");
  fmn_stack_host_on();                                   /* STACK-MSG: the host's thread, until fmn_rx_stop */
  if (k != NULL) fmn_rx_k = *k;
  if (e != NULL && *e != 0) fmn_rx_href_set(e, strlen(e));
  else if (href != NULL && hn != 0) fmn_rx_href_set(href, hn);
  else fmn_rx_href_set("http://localhost/", 17);
#ifdef FMN_LOOP_H
  FMN_POST_INIT();
  FMN_RX_WAKE_ON();
  fmn_rx_wake = 1;
#endif
  return fmn_rx_done(fmn_wasm_start(flags, n, given));
}

double fmn_rx_tick(void) {
  if (FMN_RX_HELD("fmn_rx_tick")) return -2;
  return fmn_rx_done_at(fmn_wasm_tick(), 1);
}

double fmn_rx_continue(void) {
  if (fmn_rx_pk.on) { fmn_rx_budget_end(); return -4; }  /* an idle source that was already queued: nothing to do */
#ifdef FMN_MT_WORKERS
  if (fmn_mt_rx_head != NULL && !fmn_wy_waiting()) {     /* T1c-4: the queued work has ended: the workers' items that waited for it */
    if (!fmn_wasm_enter("fmn_rx_continue: the program is not running")) return -2;
    fmn_mt_rx_run();
    fmn_wasm_leave();
    fflush(stdout);
    return fmn_rx_done_at(fmn_wasm_next(), 1);
  }
#endif
#ifdef FMN_SCHED_H
  return fmn_rx_done_at(fmn_wasm_continue(), 1);     /* GUI-R4f: the timers due at the clock run here (FMN_TIME) */
#else
  return fmn_rx_done(fmn_wasm_next());
#endif
}

double fmn_rx_ready(int32_t id, int revents) {
  if (!fmn_rx_ids_watch(id)) return fmn_rx_ignored();     /* GUI-U1 */
  if (FMN_RX_HELD("fmn_rx_ready")) return -2;
#ifdef FMN_LOOP_H
  if (!fmn_wasm_enter("fmn_rx_ready: the program is not running")) return -2;
  if (id == 0) fmn_loop_drain();
  else {
    fmn_loop_w *w = fmn_loop_find((int)id);
    if (w != NULL) w->cb(w->fd, revents, w->env);
  }
  fmn_wasm_leave();
  fflush(stdout);
#else
  (void)id; (void)revents;
#endif
  return fmn_rx_done(fmn_wasm_next());
}

/* GUI-R4e: the host thread work the program waits for: its pending asynchronous extern task tokens (fmn_loop_holds of
   runtime/fmn_loop.h; tokens marked fmn_ffi_no_hold are not counted). A reactor call never waits for them (it never polls); under
   FMN_TIME the host keeps fmn_loop.h's rule instead: while this is > 0 it neither ticks nor moves the clock, it waits for watch 0
   (fmn_post's wake fd) and calls fmn_rx_ready(0, ...) first. So a timer racing a host thread fires after the completion, as in the
   native program's own loop. 0 in a program without asynchronous extern tasks. */
int fmn_rx_holds(void) {
#ifdef FMN_MT_WORKERS
  int64_t n = (int64_t)fmn_loop_holds + fmn_mt_rx_busy();     /* T1c-4: and the busy workers (none under FMN_TIME) */
  return n > INT32_MAX ? INT32_MAX : (int)n;
#elif defined(FMN_LOOP_H)
  return fmn_loop_holds > (size_t)INT32_MAX ? INT32_MAX : (int)fmn_loop_holds;
#else
  return 0;
#endif
}

void fmn_rx_set_now(double ms) {
#ifdef FMN_SCHED_H
  fmn_clock_init();
  if (fmn_clock_virtual == 1 && ms > fmn_clock_vnow) fmn_clock_vnow = ms;
#else
  (void)ms;
#endif
}

/* R4c: after fmn_main's teardown (fmn_wasm_stop), the state that teardown leaves behind goes back to its value at load, so the next
 * fmn_rx_start runs a fresh instance of the program (as a reloaded page does). The teardown already empties and frees the effect
 * tables (managers, run queue, effect queue, timers, host bindings, Files, Browser.Events slots and live events, listener table,
 * waiting messages, misses, ports' subscribers and error text, the drawn node and titles, the ustring cache in counted programs);
 * left are the flags that refuse a second start, the id sequences the host sees (process ids, timer order, request order, decode
 * tickets), the clock, the yield settings and budget state, the counters, and this file's own state. fmn_main's next fmn_init
 * evaluates the top-level constants again. The memory allocator (slabs, free lists, the drop stack) is not program state: kept.
 * Present only in some programs, so each part is guarded by a macro of its header (the unguarded ones by one they define). */
static void fmn_rx_reset(void) {
  fmn_wasm_started = 0;
  fmn_wasm_stopping = 0;
  fmn_wasm_depth = 0;
#ifdef FMN_PORTS_API_H
  if (fmn_wasm_flags != NULL) { fmn_hv_release(fmn_wasm_flags); fmn_wasm_flags = NULL; }
  fmn_wasm_app_rc = 0;
#endif
#ifdef FMN_TAG_JUNDEF                                    /* runtime/fmn_ports.h */
  fmn_app_started = 0;
#  ifdef FMN_SCHED_H
  fmn_ports_stopped = 0;
#  endif
#endif
#ifdef FMN_SCHED_H
  memset(fmn_mgrs, 0, sizeof fmn_mgrs);                  /* fmn_platform_teardown dropped their references and set fmn_nmgr 0 */
  fmn_nmgr = 0;
  fmn_sched_guid = 0;
  fmn_sched_working = 0;
  fmn_fx_active = 0;
  fmn_tm_seq = 0;
  fmn_clock_virtual = -1; fmn_clock_vnow = 0; fmn_clock_base = 0;   /* read again: FMN_TIME starts at 0 */
  /* runtime/fmn_wasm_yield.h (appended to every reactor unit with the scheduler) */
  free(fmn_wy_acts); fmn_wy_acts = NULL; fmn_wy_a0 = fmn_wy_na = fmn_wy_capa = 0;
  fmn_wy_ready = 0; fmn_wy_max = 0; fmn_wy_slice = 0; fmn_wy_steps = 0; fmn_wy_start = 0;
  fmn_wy_spent = 0; fmn_wy_hold_timers = 0; fmn_wy_stopped = 0; fmn_wy_unlimited = 0; fmn_wy_fx_held = 0; fmn_wy_in_fx = 0;
  fmn_rx_bud_on = 0;                                     /* R5b */
#endif
#ifdef FMN_WH_PARKED                                     /* runtime/fmn_wasm_host.h: the table is freed by fmn_wasm_stop */
  fmn_wh_n_started = fmn_wh_n_completed = fmn_wh_n_cancelled = fmn_wh_n_ignored = 0;
#endif
#ifdef FMN_BX_TABLE_H                                    /* runtime/fmn_browser.h, fmn_bx_live.h: freed by fmn_bx_teardown */
  fmn_bx_seq = 0;
  fmn_bx_n_listen = fmn_bx_n_raf = fmn_bx_n_events = fmn_bx_n_more = 0;
#endif
#ifdef FMN_VDP_REDRAW                                    /* runtime/fmn_vdom_diff.h */
  memset(fmn_vdb_kinds, 0, sizeof fmn_vdb_kinds);
  fmn_vdb_lazy_hit = fmn_vdb_lazy_miss = fmn_vdb_moves = 0;
  fmn_browser_frames = 0; fmn_browser_sync = 0; fmn_browser_drawing = 0; fmn_browser_redraw = 0;
#endif
#ifdef FMN_VDEV_TICKETS                                  /* runtime/fmn_vdom_event.h: the table is freed by fmn_vdev_stop */
  fmn_vdev_live = 0;
  fmn_vdev_next_ticket = 0;
#endif
#if defined(FMN_PLATFORM_H) && defined(FMN_STATS)
  fmn_model_steps = fmn_model_inplace = fmn_model_copied = fmn_model_vcopy = fmn_model_reuse_miss = 0;
  memset(fmn_model_at, 0, sizeof fmn_model_at);
#endif
#ifdef FMN_IO_H
#  ifndef fmn_io_reset                                   /* runtime/fmn_io.h defines it in an MT program, where fmn_io_code is no variable */
#    define fmn_io_reset() (fmn_io_code = -1)
#  endif
  fmn_io_reset();
#endif
#ifdef FMN_VECTOR_H
  fmn_warn_copy_state = 0;
#endif
#ifdef FMN_UPPER_TAB_N                                   /* runtime/fmn_ustring.h (with fmn_case.h): a counted program released it */
#  ifndef FMN_RC
  fmn_us_cs = NULL;                                      /* uncounted: the string may be gone, another may take its address */
#  endif
  fmn_us_ci = fmn_us_cb = 0;
#endif
#ifdef FMN_STATS
  fmn_total_allocs = 0; fmn_peak_live = fmn_live_objects;
  fmn_n_dup = fmn_n_drop = fmn_n_free_slow = fmn_n_reuse_hit = fmn_n_reuse_miss = 0;
  fmn_n_inplace = fmn_n_copied = fmn_n_pap_steal = fmn_n_clo_steal = fmn_n_vcopy = 0;
#endif
  /* this file and fmn_host_ids.c */
  fmn_rx_n_unknown = 0;
  free(fmn_rx_href); fmn_rx_href = NULL; fmn_rx_href_n = 0;
  free(fmn_rx_pk.miss.p);
  memset(&fmn_rx_pk, 0, sizeof fmn_rx_pk);
  fmn_rx_polling = 0;
#ifdef FMN_LOOP_H                                       /* runtime/fmn_loop.h (GUI-R4e: async extern tasks, C FFI sources) */
  free(fmn_rx_wids); fmn_rx_wids = NULL; fmn_rx_nwid = fmn_rx_capwid = 0;
  fmn_rx_wake = 0;
  if (fmn_loop_nw == 0) fmn_loop_next_id = 1;            /* the wake pipe (fmn_post_fd) stays: fmn_rx_start watches it again */
  fmn_loop_holds = 0; fmn_loop_waits = 0;
#endif
#ifdef FMN_CONC_H                                       /* runtime/fmn_conc.h: its tables are freed by fmn_conc_teardown */
  fmn_conc_ids = 0; fmn_conc_sweep_at = 64;
  fmn_conc_n_spawned = fmn_conc_n_sent = fmn_conc_n_dropped = 0;
#endif
#ifdef FMN_MT_WORKERS                                   /* T1c-4: runtime/fmn_mt_rx.h */
  fmn_mt_conc_walks = fmn_mt_conc_moved = fmn_mt_conc_marked = 0;
  fmn_mt_rx_reset();
#endif
}

/* For the author of a host (T1c-4 review N4): in a program with worker threads this call waits until every worker has ended the step it is
   in, however long. A process in a long pure computation, or in a blocking read, keeps the host's thread here as long */
int fmn_rx_stop(void) {
  int rc;
#ifdef FMN_MT_WORKERS
  if (fmn_wasm_started && !fmn_wasm_stopping && fmn_wasm_depth == 0) fmn_mt_workers_stop();   /* T1c-4: joined before anything is dropped */
#endif
#ifdef FMN_SCHED_H
  fmn_rx_unpark();                                       /* the manager stays queued: dropped with the queue */
  (void)fmn_wasm_yield_drop();
#endif
  if (!fmn_wasm_started || fmn_wasm_stopping || fmn_wasm_depth != 0) return fmn_wasm_stop();   /* FMN_E_INVALID, nothing reset */
#ifdef FMN_PORTS_API_H
  if (fmn_wasm_app_rc != FMN_OK) {                       /* the start failed (the flags): fmn_main ended before init, so its teardown */
    fmn_rx_unwatch_all();                                /* would drop a model never made; nothing ran: only the reset (the */
    fmn_rx_reset();                                      /* top-level constants of that start stay allocated) */
    fmn_stack_host_off();
    return 0;
  }
#endif
  fmn_rx_ids_report();                                   /* GUI-U1: FMN_STATS */
  rc = fmn_wasm_stop();
  fmn_rx_unwatch_all();
  fmn_rx_reset();                                        /* R4c: fmn_rx_start may start the program again */
  fmn_stack_host_off();
  return rc;
}

int fmn_rx_error_code(void) { return fmn_wasm_error_code(); }
const char *fmn_rx_error(void) { return fmn_wasm_error(); }
const char *fmn_rx_ports(void) { return fmn_wasm_ports(); }

#if defined(FMN_PORTS_API_H) && defined(FMN_SCHED_H)
/* GUI-R4g: a send in the nested window, as fmn_wasm_send from inside an outgoing callback (E3 D12): the update runs at once, ahead of
   the work the stop left queued (the drain is marked working, so nothing is settled or drained here); that work, and what the
   update queued, waits for fmn_rx_continue (-3), in Elm's order */
static double fmn_rx_nested_send(int port, const char *json, size_t n, void **hs, size_t nh) {
  int rc, working = fmn_sched_working;
  size_t k;
  if (!fmn_wasm_started || port < 0 || port >= fmn_nmgr || fmn_mgrs[port].kind != FMN_MGR_PORT_IN) {
    for (k = 0; k < nh; k++) fmn_hv_release((fmn_hv)hs[k]);
    return fmn_wasm_fail(FMN_E_NO_PORT, "fmn_rx_send: no such incoming port");
  }
  fmn_rx_nesting = 1;
  fmn_wasm_depth++;
  fmn_sched_working = 1;
  rc = nh == 0 ? fmn_port_send_json(fmn_mgrs[port].name, json, n) : fmn_wasm_send_vectors(port, json, n, (fmn_hv *)hs, nh);
  fmn_sched_working = working;
  fmn_wasm_depth--;
  fflush(stdout);
  if (rc != FMN_OK) return fmn_wasm_fail(rc, fmn_port_error());
  if (fmn_rq_len != 0) fmn_wy_stopped = 1;               /* the queued processes wait for fmn_rx_continue */
  return fmn_wasm_next();
}
#endif

double fmn_rx_send(int port, const char *json, size_t n, const fmn_rx_vec *att, size_t natt) {
#if defined(FMN_PORTS_API_H) && defined(FMN_SCHED_H)
  void **hs = NULL;
  size_t k;
  double r;
  if (!fmn_rx_ids_port_in(port)) return fmn_rx_ignored();   /* GUI-U1: before the attachments are read */
  if (FMN_RX_HELD("fmn_rx_send")) return -2;
  if (natt != 0) {
    hs = (void **)calloc(natt, sizeof *hs);
    if (hs == NULL) fmn_oom();
    for (k = 0; k < natt; k++) {
      fmn_hv h = att[k].elem <= 9 ? fmn_wasm_vector_alloc((int)att[k].elem, (size_t)att[k].len) : NULL;
      if (h == NULL) {
        while (k > 0) fmn_wasm_vector_free((fmn_hv)hs[--k]);
        free(hs);
        return fmn_wasm_fail(FMN_E_INVALID, "fmn_rx_send: an attachment's element kind is not one of enum fmn_el");
      }
      if (att[k].len != 0) memcpy(fmn_wasm_vector_data(h), att[k].data, (size_t)att[k].len * FMN_RX_VEC_SIZE(att[k].elem));
      hs[k] = (void *)h;
    }
  }
  r = fmn_rx_nest ? fmn_rx_nested_send(port, json, n, hs, natt) : fmn_wasm_send(port, json, n, hs, natt);
  free(hs);
  return fmn_rx_done(r);
#else
  (void)port; (void)json; (void)n; (void)att; (void)natt;
  return fmn_rx_ignored();                                    /* GUI-U1: no incoming port was issued */
#endif
}

double fmn_rx_check(int port, const char *json, size_t n) {
  if (!fmn_rx_ids_port_in(port)) { fmn_rx_n_unknown++; return 0; }   /* GUI-U1: its send is ignored too */
#if defined(FMN_PORTS_API_H) && defined(FMN_SCHED_H)
  return fmn_wasm_check(port, json, n);
#else
  (void)json; (void)n;
  return 0;
#endif
}

double fmn_rx_complete(int32_t token, int ok, const char *p, size_t n) {
  if (!fmn_rx_ids_host(token, 0)) return fmn_rx_ignored();  /* GUI-U1 */
  if (FMN_RX_HELD("fmn_rx_complete")) return -2;
  return fmn_rx_done(fmn_wasm_complete(token, ok, p, n));
}

double fmn_rx_http_done(int32_t token, const char *p, size_t n) {
  if (!fmn_rx_ids_host(token, 1)) return fmn_rx_ignored();  /* GUI-U1 (also without the feature: nothing was issued) */
#ifdef FMN_BIND_HTTP
  if (FMN_RX_HELD("fmn_rx_http_done")) return -2;
  return fmn_rx_done(fmn_wasm_http_done(token, p, n));
#else
  (void)p; (void)n;
  return fmn_rx_ignored();
#endif
}

double fmn_rx_http_progress(int32_t token, const char *p, size_t n) {
  if (!fmn_rx_ids_host(token, 1)) return fmn_rx_ignored();  /* GUI-U1 (also without the feature: nothing was issued) */
#ifdef FMN_BIND_HTTP
  if (FMN_RX_HELD("fmn_rx_http_progress")) return -2;
  return fmn_rx_done(fmn_wasm_http_progress(token, p, n));
#else
  (void)p; (void)n;
  return fmn_rx_ignored();
#endif
}

double fmn_rx_file_done(int32_t token, const char *p, size_t n) {
  if (!fmn_rx_ids_host(token, 2)) return fmn_rx_ignored();  /* GUI-U1 (also without the feature: nothing was issued) */
#ifdef FMN_FILE_H
  if (FMN_RX_HELD("fmn_rx_file_done")) return -2;
  return fmn_rx_done(fmn_wasm_file_done(token, p, n));
#else
  (void)p; (void)n;
  return fmn_rx_ignored();
#endif
}

#ifdef FMN_VDEV_FACT
int fmn_rx_dom_kind(void) { return fmn_wasm_dom_kind(); }
void fmn_rx_dom_root(const uint8_t *p, size_t n) { fmn_wasm_dom_root(p, n); }
int fmn_rx_event_decode(uint32_t hid, const char *json, size_t n) {
  if (!fmn_rx_ids_handler(hid)) { fmn_rx_n_unknown++; return 0; }   /* GUI-U1: as an unknown handler always did, now counted */
  return fmn_wasm_event_decode(hid, json, n);
}
const char *fmn_rx_event_misses(void) { return fmn_wasm_event_misses(); }
double fmn_rx_event_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync) {
  if (!fmn_rx_ids_ticket(ticket)) return fmn_rx_ignored();  /* GUI-U1: the chains are not read */
  if (FMN_RX_HELD("fmn_rx_event_send")) return -2;
  return fmn_rx_done(fmn_wasm_event_send(ticket, chains, nc, sync));
}
void fmn_rx_event_drop(uint32_t ticket) {
  if (!fmn_rx_ids_ticket(ticket)) { fmn_rx_n_unknown++; return; }   /* GUI-U1 */
  fmn_wasm_event_drop(ticket);
}
void fmn_rx_event_release(uint32_t id) {
  if (!fmn_rx_ids_event(id)) { fmn_rx_n_unknown++; return; }        /* GUI-U1 */
  fmn_wasm_event_release(id);
}
double fmn_rx_frame(void) {
  if (FMN_RX_HELD("fmn_rx_frame")) return -2;
  return fmn_rx_done(fmn_wasm_frame());
}
double fmn_rx_url_change(const char *href, size_t n) {
  if (FMN_RX_HELD("fmn_rx_url_change")) return -2;
  if (href != NULL) fmn_rx_href_set(href, n);
  return fmn_rx_done(fmn_wasm_url_change());
}
double fmn_rx_url_request(const char *href, size_t n) {
  if (FMN_RX_HELD("fmn_rx_url_request")) return -2;
  return fmn_rx_done(fmn_wasm_url_request(href, n));
}
#else
int fmn_rx_dom_kind(void) { return -1; }
void fmn_rx_dom_root(const uint8_t *p, size_t n) { (void)p; (void)n; }
int fmn_rx_event_decode(uint32_t hid, const char *json, size_t n) { (void)hid; (void)json; (void)n; fmn_rx_n_unknown++; return 0; }
const char *fmn_rx_event_misses(void) { return "[]"; }
double fmn_rx_event_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync) {
  (void)ticket; (void)chains; (void)nc; (void)sync;
  return fmn_rx_ignored();                                  /* GUI-U1: no ticket was issued */
}
void fmn_rx_event_drop(uint32_t ticket) { (void)ticket; fmn_rx_n_unknown++; }
void fmn_rx_event_release(uint32_t id) { (void)id; fmn_rx_n_unknown++; }
double fmn_rx_frame(void) { return fmn_wasm_fail(FMN_E_INVALID, "fmn_rx_frame: the program has no view"); }
double fmn_rx_url_change(const char *href, size_t n) {
  (void)href; (void)n;
  return fmn_wasm_fail(FMN_E_INVALID, "fmn_rx_url_change: the program has no view");
}
double fmn_rx_url_request(const char *href, size_t n) {
  (void)href; (void)n;
  return fmn_wasm_fail(FMN_E_INVALID, "fmn_rx_url_request: the program has no view");
}
#endif

#ifdef FMN_BX_TABLE_H
double fmn_rx_global_event(int32_t token, int32_t id, const char *json, size_t n) {
  if (!fmn_rx_ids_bx(token, FMN_BIND_BX_ON)) { fmn_host_dom_end(id); return fmn_rx_ignored(); }   /* GUI-U1: the host's id ends */
  if (FMN_RX_HELD("fmn_rx_global_event")) return -2;
  return fmn_rx_done(fmn_wasm_global_event(token, id, json, n));
}
double fmn_rx_dom_done(int32_t token, int ok, const char *p, size_t n) {
  if (!fmn_rx_ids_bx(token, FMN_BIND_BX_DOM)) return fmn_rx_ignored();   /* GUI-U1 */
  if (FMN_RX_HELD("fmn_rx_dom_done")) return -2;
  return fmn_rx_done(fmn_wasm_dom_done(token, ok, p, n));
}
double fmn_rx_raf(int32_t token, double time) {
  if (!fmn_rx_ids_bx(token, FMN_BIND_BX_RAF)) return fmn_rx_ignored();   /* GUI-U1 */
  if (FMN_RX_HELD("fmn_rx_raf")) return -2;
  return fmn_rx_done(fmn_wasm_raf(token, time));
}
/* the grown snapshot of the parked decode's event (NULL or n 0: nothing new): the receive runs again */
double fmn_rx_dom_more(int32_t id, const char *json, size_t n) {
  int k;
  if (!fmn_rx_pk.on || id != fmn_rx_pk.id) return fmn_rx_ignored();   /* late or unknown: ignored (GUI-U1: counted) */
  k = fmn_bx_live_by_id(id);
  if (json != NULL && n != 0 && k >= 0 && fmn_rx_pk.rounds < 64) {
    fmn_ref text = fmn_str_new(json, (int64_t)n), nv = fmn_json_parse(text);
    FMN_RC_DROP(text);
    if (nv != NULL) {
      FMN_RC_DROP(fmn_bx_lv[k].cur);
      fmn_bx_lv[k].cur = nv;
      fmn_bx_n_more++;
    } else fmn_rx_pk.nomore = id;
  } else fmn_rx_pk.nomore = id;
  fmn_rx_unpark();
  if (!fmn_wasm_enter("fmn_rx_dom_more: the program is not running")) return -2;
  fmn_wy_stopped = 0;
  fmn_sched_enqueue(NULL);
  fmn_wasm_leave();
  fflush(stdout);
  return fmn_rx_done(fmn_wasm_next());
}
#else
static double fmn_rx_no_globals(const char *what) { (void)what; return fmn_rx_ignored(); }   /* GUI-U1: no token was issued */
double fmn_rx_global_event(int32_t token, int32_t id, const char *json, size_t n) {
  (void)token; (void)id; (void)json; (void)n;
  return fmn_rx_no_globals("fmn_rx_global_event: the program has no Browser.Events listener");
}
double fmn_rx_dom_done(int32_t token, int ok, const char *p, size_t n) {
  (void)token; (void)ok; (void)p; (void)n;
  return fmn_rx_no_globals("fmn_rx_dom_done: the program has no Browser.Dom call");
}
double fmn_rx_raf(int32_t token, double time) {
  (void)token; (void)time;
  return fmn_rx_no_globals("fmn_rx_raf: the program has no animation frame request");
}
double fmn_rx_dom_more(int32_t id, const char *json, size_t n) {
  (void)id; (void)json; (void)n;
  return fmn_rx_ignored();
}
#endif
