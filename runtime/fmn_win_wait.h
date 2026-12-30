/* fmn_win_wait.h -- WIN-B (RW1, RW2): poll(2) for runtime/fmn_loop.h on Windows: WaitForMultipleObjects on the wake event, stdin and the
 * watched handles. Empty on every other target. Emitted just after fmn_loop.h, whose fmn_loop_wait calls fmn_win_poll.
 *
 *   - Level triggered, as poll: every wait starts by asking each watch whether it is ready now (WSAPoll for sockets, a wait of 0 ms for
 *     handles, fmn_win_in_ready for stdin) and only blocks when none is; after the wait it asks again.
 *   - Sockets: all of them share one event (WSAEventSelect with the union of the events of the socket's watches), so they take one
 *     place in the wait, however many they are. WSAEventSelect makes a socket non-blocking. WSAEnumNetworkEvents clears the records
 *     before WSAPoll looks, so something that comes in between sets the event again.
 *     But FD_WRITE comes only after a send that failed with WSAEWOULDBLOCK. Who learns from WSAPoll that a socket is full, and so does
 *     not send, gets no event when it has room again: while a POLLOUT watch is not ready the wait asks again every FMN_WIN_OUT_MS.
 *     Without such a watch nothing wakes up more often.
 *   - A refused connection (WIN-C): WSAPoll does not report it before Windows 10 2004, and WSAEnumNetworkEvents tells it once. It is kept
 *     (fmn_win_ref) until a callback of the socket has been called with it, also when the watch is replaced before that. A connection that
 *     was refused before its socket was watched is asked for with select, once per watch.
 *   - WaitForMultipleObjects takes 64 handles. When there are more, the first ones are waited for directly and the thread pool waits for the
 *     rest (RegisterWaitForSingleObject), which sets one more event of this file. There is no limit.
 * In a native .gui nothing here runs: the GUI host waits (runtime/fmn_host.h). */
#ifndef FMN_WIN_WAIT_H
#define FMN_WIN_WAIT_H
#ifdef _WIN32

typedef struct { long events; int err[10]; } fmn_win_netev;          /* WSANETWORKEVENTS */
__declspec(dllimport) int __stdcall WSAEventSelect(uintptr_t, void *, long);
__declspec(dllimport) int __stdcall WSAEnumNetworkEvents(uintptr_t, void *, fmn_win_netev *);
__declspec(dllimport) int __stdcall WSAPoll(struct pollfd *, unsigned long, int);
__declspec(dllimport) unsigned long __stdcall WaitForMultipleObjects(unsigned long, void *const *, int, unsigned long);
__declspec(dllimport) int __stdcall RegisterWaitForSingleObject(void **, void *, void (__stdcall *)(void *, unsigned char), void *, unsigned long, unsigned long);
__declspec(dllimport) int __stdcall UnregisterWaitEx(void *, void *);

struct sockaddr;
__declspec(dllimport) int __stdcall getsockname(uintptr_t, struct sockaddr *, int *);
__declspec(dllimport) int __stdcall getpeername(uintptr_t, struct sockaddr *, int *);
typedef struct { unsigned n; uintptr_t s[1]; } fmn_win_set;          /* an fd_set with one place */
typedef struct { long sec, usec; } fmn_win_tv;
__declspec(dllimport) int __stdcall select(int, fmn_win_set *, fmn_win_set *, fmn_win_set *, const fmn_win_tv *);

#define FMN_WIN_WAIT_MAX 64                          /* MAXIMUM_WAIT_OBJECTS */
#define FMN_WIN_OUT_MS 20

static void *fmn_win_sock_ev, *fmn_win_more_ev;      /* the event of the sockets; the one set by the thread pool */
static struct pollfd *fmn_win_pf;                    /* the sockets of a wait, and their places in fmn_loop_pf */
static size_t *fmn_win_pf_at;
static void **fmn_win_hs, **fmn_win_regs;            /* the handles of a wait; the registered waits */
static size_t fmn_win_cap;

static void fmn_win_grow(size_t n) {
  size_t cap = n < 16 ? 16 : 2 * n;
  if (n <= fmn_win_cap) return;
  fmn_win_pf = (struct pollfd *)realloc(fmn_win_pf, cap * sizeof *fmn_win_pf);
  fmn_win_pf_at = (size_t *)realloc(fmn_win_pf_at, cap * sizeof *fmn_win_pf_at);
  fmn_win_hs = (void **)realloc(fmn_win_hs, cap * sizeof *fmn_win_hs);
  fmn_win_regs = (void **)realloc(fmn_win_regs, cap * sizeof *fmn_win_regs);
  if (fmn_win_pf == NULL || fmn_win_pf_at == NULL || fmn_win_hs == NULL || fmn_win_regs == NULL) fmn_oom();
  fmn_win_cap = cap;
}

/* the refused connections that no callback has been told of: the socket and its own address (a socket that gets the same number later
   has another one) */
typedef struct { uintptr_t s; int n; char name[128]; } fmn_win_refused;
static fmn_win_refused *fmn_win_ref;
static size_t fmn_win_nref, fmn_win_cref;

static int fmn_win_sock_name(uintptr_t s, char *name) {
  int n = 128;
  memset(name, 0, 128);
  return getsockname(s, (struct sockaddr *)name, &n) == 0 ? n : 0;
}
static void fmn_win_ref_told(uintptr_t s) {          /* fmn_loop_wait: a callback of s is about to run */
  size_t i;
  for (i = 0; i < fmn_win_nref; i++) if (fmn_win_ref[i].s == s) { fmn_win_ref[i] = fmn_win_ref[--fmn_win_nref]; return; }
}
static void fmn_win_ref_add(uintptr_t s) {
  fmn_win_ref_told(s);
  if (fmn_win_nref == fmn_win_cref) {
    fmn_win_cref = fmn_win_cref == 0 ? 4 : 2 * fmn_win_cref;
    fmn_win_ref = (fmn_win_refused *)realloc(fmn_win_ref, fmn_win_cref * sizeof *fmn_win_ref);
    if (fmn_win_ref == NULL) fmn_oom();
  }
  fmn_win_ref[fmn_win_nref].s = s;
  fmn_win_ref[fmn_win_nref].n = fmn_win_sock_name(s, fmn_win_ref[fmn_win_nref].name);
  fmn_win_nref++;
  fmn_loop_sock_told = fmn_win_ref_told;
}
/* s was refused before it was watched */
static int fmn_win_ref_ask(uintptr_t s) {
  fmn_win_set x;
  fmn_win_tv now = { 0, 0 };
  char name[128];
  int n = (int)sizeof name;
  x.n = 1; x.s[0] = s;                               /* the third set: a connection that failed, or urgent data (then there is a peer) */
  return select(0, NULL, NULL, &x, &now) == 1 && getpeername(s, (struct sockaddr *)name, &n) != 0;
}
/* forget the sockets that nobody watches any more, and a number that is another socket's now */
static void fmn_win_ref_tidy(void) {
  size_t i, j;
  for (i = fmn_win_nref; i-- > 0;) {
    char name[128];
    int watched = 0;
    for (j = 0; j < fmn_loop_nw; j++) if (fmn_loop_ws[j].kind == FMN_WATCH_SOCKET && (uintptr_t)fmn_loop_ws[j].fd == fmn_win_ref[i].s) watched = 1;
    if (!watched || fmn_win_sock_name(fmn_win_ref[i].s, name) != fmn_win_ref[i].n || memcmp(name, fmn_win_ref[i].name, sizeof name) != 0)
      fmn_win_ref[i] = fmn_win_ref[--fmn_win_nref];
  }
}

/* a selected socket's watch ends (fmn_loop_unwatch): the socket leaves the event; another watch of it selects it again */
static void fmn_win_sock_gone(uintptr_t s) {
  size_t i;
  WSAEventSelect(s, NULL, 0);
  for (i = 0; i < fmn_loop_nw; i++) if (fmn_loop_ws[i].kind == FMN_WATCH_SOCKET && (uintptr_t)fmn_loop_ws[i].fd == s) fmn_loop_ws[i].sel = 0;
}
static void fmn_win_sock_select(size_t at) {
  uintptr_t s = (uintptr_t)fmn_loop_ws[at].fd;
  size_t i;
  long m = 32;                                       /* FD_CLOSE */
  for (i = 0; i < fmn_loop_nw; i++)
    if (fmn_loop_ws[i].kind == FMN_WATCH_SOCKET && (uintptr_t)fmn_loop_ws[i].fd == s) {
      if (fmn_loop_ws[i].events & POLLIN) m |= 1 | 4 | 8;                   /* FD_READ, FD_OOB, FD_ACCEPT */
      if (fmn_loop_ws[i].events & POLLOUT) m |= 2 | 16;                     /* FD_WRITE, FD_CONNECT */
      fmn_loop_ws[i].sel = 1;
    }
  fmn_loop_sock_gone = fmn_win_sock_gone;
  WSAEventSelect(s, fmn_win_sock_ev, m);             /* a socket that is closed: WSAPoll says POLLNVAL */
}

/* the revents of the n entries of fmn_loop_pf (0: the wake event; i: the watch i - 1) as they are now: how many are not 0. `sel`: a
   wait follows, so the sockets are selected and the records of their events are cleared */
static int fmn_win_scan(size_t n, int sel) {
  size_t i, k, ns = 0;
  int r = 0;
  for (i = 1; i < n; i++)
    if (fmn_loop_ws[i - 1].kind == FMN_WATCH_SOCKET) {
      fmn_win_pf[ns].fd = fmn_loop_pf[i].fd; fmn_win_pf[ns].events = (short)(fmn_loop_pf[i].events & (POLLIN | POLLOUT)); fmn_win_pf[ns].revents = 0;
      fmn_win_pf_at[ns++] = i;
    }
  if (fmn_win_nref != 0) fmn_win_ref_tidy();
  if (ns != 0) {
    if (sel) {
      if (fmn_win_sock_ev == NULL) fmn_win_sock_ev = fmn_win_event();
      ResetEvent(fmn_win_sock_ev);
      for (k = 0; k < ns; k++) {
        fmn_win_netev e;
        if (!fmn_loop_ws[fmn_win_pf_at[k] - 1].sel) {
          fmn_win_sock_select(fmn_win_pf_at[k] - 1);
          if (fmn_win_ref_ask(fmn_win_pf[k].fd)) fmn_win_ref_add(fmn_win_pf[k].fd);
        }
        e.events = 0;
        if (WSAEnumNetworkEvents(fmn_win_pf[k].fd, NULL, &e) == 0 && (e.events & 16) && e.err[4] != 0) fmn_win_ref_add(fmn_win_pf[k].fd);
      }
    }
    if (WSAPoll(fmn_win_pf, (unsigned long)ns, 0) < 0) for (k = 0; k < ns; k++) fmn_win_pf[k].revents = POLLNVAL;
#ifdef FMN_WIN_OLD_POLL                              /* a test: WSAPoll as before Windows 10 2004 */
    for (k = 0; k < ns; k++) if (fmn_win_pf[k].revents & POLLERR) fmn_win_pf[k].revents = 0;
#endif
    for (k = 0; k < ns; k++) fmn_loop_pf[fmn_win_pf_at[k]].revents |= fmn_win_pf[k].revents;
    for (i = 0; i < fmn_win_nref; i++)
      for (k = 0; k < ns; k++) if (fmn_win_pf[k].fd == fmn_win_ref[i].s) fmn_loop_pf[fmn_win_pf_at[k]].revents |= POLLERR | POLLHUP;
  }
  for (i = 0; i < n; i++) {
    int kind = i == 0 ? FMN_WATCH_HANDLE : fmn_loop_ws[i - 1].kind;
    if (kind == FMN_LOOP_STDIN) { if (fmn_win_in_ready()) fmn_loop_pf[i].revents = POLLIN; }
    else if (kind == FMN_WATCH_HANDLE) {
      unsigned long w = WaitForSingleObject((void *)fmn_loop_pf[i].fd, 0);
      if (w == 0xFFFFFFFFul) fmn_loop_pf[i].revents = POLLNVAL; else if (w != 258) fmn_loop_pf[i].revents = POLLIN;     /* WAIT_FAILED, WAIT_TIMEOUT */
    }
    if (fmn_loop_pf[i].revents != 0) r++;
  }
  return r;
}

static void __stdcall fmn_win_pool_cb(void *env, unsigned char timeout) { (void)env; (void)timeout; SetEvent(fmn_win_more_ev); }

static double fmn_win_wait_now(void) { struct timespec c; clock_gettime(CLOCK_MONOTONIC, &c); return (double)c.tv_sec * 1000 + (double)c.tv_nsec / 1e6; }

/* poll(fmn_loop_pf, n, t) */
static FMN_UNUSED int fmn_win_poll(size_t n, int t) {
  size_t i, nh = 0, direct, nr = 0;
  int r, sock = 0, out = 0;
  double end = 0;
  fmn_win_grow(n + 2);
  r = fmn_win_scan(n, t != 0);
  if (r != 0 || t == 0) return r;
  for (i = 0; i < n; i++) {
    int kind = i == 0 ? FMN_WATCH_HANDLE : fmn_loop_ws[i - 1].kind;
    if (kind == FMN_WATCH_HANDLE) fmn_win_hs[nh++] = (void *)fmn_loop_pf[i].fd;
    else if (kind == FMN_LOOP_STDIN) { fmn_win_hs[nh++] = fmn_win_hs[1]; fmn_win_hs[1] = fmn_win_in_arm(); }       /* near the front: waited for directly */
    else {
      if (fmn_loop_pf[i].events & POLLOUT) out = 1;  /* not ready: the scan said so */
      if (!sock) { sock = 1; fmn_win_hs[nh++] = fmn_win_hs[1]; fmn_win_hs[1] = fmn_win_sock_ev; }
    }
  }
  direct = nh;
  if (nh > FMN_WIN_WAIT_MAX) {
    void *more;
    direct = FMN_WIN_WAIT_MAX;
    if (fmn_win_more_ev == NULL) fmn_win_more_ev = fmn_win_event();
    ResetEvent(fmn_win_more_ev);
    for (i = direct - 1; i < nh; i++)                /* 0xC: WT_EXECUTEINWAITTHREAD | WT_EXECUTEONLYONCE */
      if (RegisterWaitForSingleObject(&fmn_win_regs[nr], fmn_win_hs[i], fmn_win_pool_cb, NULL, 0xFFFFFFFFul, 0xC)) nr++;
      else { fflush(stdout); fprintf(stderr, "the program's loop cannot wait for %lu handles (error %lu)\n", (unsigned long)nh, GetLastError()); exit(1); }
    more = fmn_win_more_ev;
    fmn_win_hs[direct - 1] = more;
  }
  if (out && t > 0) end = fmn_win_wait_now() + t;
  for (;;) {
    unsigned long ms = t < 0 ? 0xFFFFFFFFul : (unsigned long)t, w;
    int part = 0;                                    /* this wait is a part of the caller's */
    if (out) {
      double left = t < 0 ? FMN_WIN_OUT_MS + 1 : end - fmn_win_wait_now();
      part = left > FMN_WIN_OUT_MS;
      ms = part ? FMN_WIN_OUT_MS : left <= 0 ? 0 : (unsigned long)left + 1;       /* rounded up: never early */
    }
    w = WaitForMultipleObjects((unsigned long)direct, fmn_win_hs, 0, ms);
    if (w == 0xFFFFFFFFul) Sleep(1);                 /* a handle closed since the scan: the next scan says which */
    if (!part || w != 258) { r = fmn_win_scan(n, 0); break; }                /* 258: WAIT_TIMEOUT */
    r = fmn_win_scan(n, 1);                          /* 1: the wait may go on */
    if (r != 0) break;
  }
  for (i = 0; i < nr; i++) UnregisterWaitEx(fmn_win_regs[i], (void *)(intptr_t)-1);         /* -1: also waits for a callback that runs */
  return r;
}
#endif /* _WIN32 */
#endif /* FMN_WIN_WAIT_H */
