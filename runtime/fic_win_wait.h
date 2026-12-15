/* fic_win_wait.h -- WIN-B (RW1, RW2): poll(2) for runtime/fic_loop.h on Windows: WaitForMultipleObjects on the wake event, stdin and the
 * watched handles. Empty on every other target. Emitted just after fic_loop.h, whose fic_loop_wait calls fic_win_poll.
 *
 *   - Level triggered, as poll: every wait starts by asking each watch whether it is ready now (WSAPoll for sockets, a wait of 0 ms for
 *     handles, fic_win_in_ready for stdin) and only blocks when none is; after the wait it asks again.
 *   - Sockets: all of them share one event (WSAEventSelect with the union of the events of the socket's watches), so they take one
 *     place in the wait, however many they are. WSAEventSelect makes a socket non-blocking. WSAEnumNetworkEvents clears the records
 *     before WSAPoll looks, so something that comes in between sets the event again.
 *     But FD_WRITE comes only after a send that failed with WSAEWOULDBLOCK. Who learns from WSAPoll that a socket is full, and so does
 *     not send, gets no event when it has room again: while a POLLOUT watch is not ready the wait asks again every FIC_WIN_OUT_MS.
 *     Without such a watch nothing wakes up more often.
 *   - WaitForMultipleObjects takes 64 handles. When there are more, the first ones are waited for directly and the thread pool waits for the
 *     rest (RegisterWaitForSingleObject), which sets one more event of this file. There is no limit.
 * In a native .gui nothing here runs: the GUI host waits (runtime/fic_host.h). */
#ifndef FIC_WIN_WAIT_H
#define FIC_WIN_WAIT_H
#ifdef _WIN32

typedef struct { long events; int err[10]; } fic_win_netev;          /* WSANETWORKEVENTS */
__declspec(dllimport) int __stdcall WSAEventSelect(uintptr_t, void *, long);
__declspec(dllimport) int __stdcall WSAEnumNetworkEvents(uintptr_t, void *, fic_win_netev *);
__declspec(dllimport) int __stdcall WSAPoll(struct pollfd *, unsigned long, int);
__declspec(dllimport) unsigned long __stdcall WaitForMultipleObjects(unsigned long, void *const *, int, unsigned long);
__declspec(dllimport) int __stdcall RegisterWaitForSingleObject(void **, void *, void (__stdcall *)(void *, unsigned char), void *, unsigned long, unsigned long);
__declspec(dllimport) int __stdcall UnregisterWaitEx(void *, void *);

#define FIC_WIN_WAIT_MAX 64                          /* MAXIMUM_WAIT_OBJECTS */
#define FIC_WIN_OUT_MS 20

static void *fic_win_sock_ev, *fic_win_more_ev;      /* the event of the sockets; the one set by the thread pool */
static struct pollfd *fic_win_pf;                    /* the sockets of a wait, and their places in fic_loop_pf */
static size_t *fic_win_pf_at;
static void **fic_win_hs, **fic_win_regs;            /* the handles of a wait; the registered waits */
static size_t fic_win_cap;

static void fic_win_grow(size_t n) {
  size_t cap = n < 16 ? 16 : 2 * n;
  if (n <= fic_win_cap) return;
  fic_win_pf = (struct pollfd *)realloc(fic_win_pf, cap * sizeof *fic_win_pf);
  fic_win_pf_at = (size_t *)realloc(fic_win_pf_at, cap * sizeof *fic_win_pf_at);
  fic_win_hs = (void **)realloc(fic_win_hs, cap * sizeof *fic_win_hs);
  fic_win_regs = (void **)realloc(fic_win_regs, cap * sizeof *fic_win_regs);
  if (fic_win_pf == NULL || fic_win_pf_at == NULL || fic_win_hs == NULL || fic_win_regs == NULL) abort();
  fic_win_cap = cap;
}

/* a selected socket's watch ends (fic_loop_unwatch): the socket leaves the event; another watch of it selects it again */
static void fic_win_sock_gone(uintptr_t s) {
  size_t i;
  WSAEventSelect(s, NULL, 0);
  for (i = 0; i < fic_loop_nw; i++) if (fic_loop_ws[i].kind == FIC_WATCH_SOCKET && (uintptr_t)fic_loop_ws[i].fd == s) fic_loop_ws[i].sel = 0;
}
static void fic_win_sock_select(size_t at) {
  uintptr_t s = (uintptr_t)fic_loop_ws[at].fd;
  size_t i;
  long m = 32;                                       /* FD_CLOSE */
  for (i = 0; i < fic_loop_nw; i++)
    if (fic_loop_ws[i].kind == FIC_WATCH_SOCKET && (uintptr_t)fic_loop_ws[i].fd == s) {
      if (fic_loop_ws[i].events & POLLIN) m |= 1 | 4 | 8;                   /* FD_READ, FD_OOB, FD_ACCEPT */
      if (fic_loop_ws[i].events & POLLOUT) m |= 2 | 16;                     /* FD_WRITE, FD_CONNECT */
      fic_loop_ws[i].sel = 1;
    }
  fic_loop_sock_gone = fic_win_sock_gone;
  WSAEventSelect(s, fic_win_sock_ev, m);             /* a socket that is closed: WSAPoll says POLLNVAL */
}

/* the revents of the n entries of fic_loop_pf (0: the wake event; i: the watch i - 1) as they are now: how many are not 0. `sel`: a
   wait follows, so the sockets are selected and the records of their events are cleared */
static int fic_win_scan(size_t n, int sel) {
  size_t i, k, ns = 0;
  int r = 0;
  for (i = 1; i < n; i++)
    if (fic_loop_ws[i - 1].kind == FIC_WATCH_SOCKET) {
      fic_win_pf[ns].fd = fic_loop_pf[i].fd; fic_win_pf[ns].events = (short)(fic_loop_pf[i].events & (POLLIN | POLLOUT)); fic_win_pf[ns].revents = 0;
      fic_win_pf_at[ns++] = i;
    }
  if (ns != 0) {
    if (sel) {
      if (fic_win_sock_ev == NULL) fic_win_sock_ev = fic_win_event();
      ResetEvent(fic_win_sock_ev);
      for (k = 0; k < ns; k++) {
        fic_win_netev e;
        if (!fic_loop_ws[fic_win_pf_at[k] - 1].sel) fic_win_sock_select(fic_win_pf_at[k] - 1);
        e.events = 0;
        if (WSAEnumNetworkEvents(fic_win_pf[k].fd, NULL, &e) == 0 && (e.events & 16) && e.err[4] != 0)
          fic_loop_pf[fic_win_pf_at[k]].revents = POLLERR | POLLHUP;       /* a refused connection: WSAPoll before Windows 10 2004 does not report it */
      }
    }
    if (WSAPoll(fic_win_pf, (unsigned long)ns, 0) < 0) for (k = 0; k < ns; k++) fic_win_pf[k].revents = POLLNVAL;
    for (k = 0; k < ns; k++) fic_loop_pf[fic_win_pf_at[k]].revents |= fic_win_pf[k].revents;
  }
  for (i = 0; i < n; i++) {
    int kind = i == 0 ? FIC_WATCH_HANDLE : fic_loop_ws[i - 1].kind;
    if (kind == FIC_LOOP_STDIN) { if (fic_win_in_ready()) fic_loop_pf[i].revents = POLLIN; }
    else if (kind == FIC_WATCH_HANDLE) {
      unsigned long w = WaitForSingleObject((void *)fic_loop_pf[i].fd, 0);
      if (w == 0xFFFFFFFFul) fic_loop_pf[i].revents = POLLNVAL; else if (w != 258) fic_loop_pf[i].revents = POLLIN;     /* WAIT_FAILED, WAIT_TIMEOUT */
    }
    if (fic_loop_pf[i].revents != 0) r++;
  }
  return r;
}

static void __stdcall fic_win_pool_cb(void *env, unsigned char timeout) { (void)env; (void)timeout; SetEvent(fic_win_more_ev); }

static double fic_win_wait_now(void) { struct timespec c; clock_gettime(CLOCK_MONOTONIC, &c); return (double)c.tv_sec * 1000 + (double)c.tv_nsec / 1e6; }

/* poll(fic_loop_pf, n, t) */
static FIC_UNUSED int fic_win_poll(size_t n, int t) {
  size_t i, nh = 0, direct, nr = 0;
  int r, sock = 0, out = 0;
  double end = 0;
  fic_win_grow(n + 2);
  r = fic_win_scan(n, t != 0);
  if (r != 0 || t == 0) return r;
  for (i = 0; i < n; i++) {
    int kind = i == 0 ? FIC_WATCH_HANDLE : fic_loop_ws[i - 1].kind;
    if (kind == FIC_WATCH_HANDLE) fic_win_hs[nh++] = (void *)fic_loop_pf[i].fd;
    else if (kind == FIC_LOOP_STDIN) { fic_win_hs[nh++] = fic_win_hs[1]; fic_win_hs[1] = fic_win_in_arm(); }       /* near the front: waited for directly */
    else {
      if (fic_loop_pf[i].events & POLLOUT) out = 1;  /* not ready: the scan said so */
      if (!sock) { sock = 1; fic_win_hs[nh++] = fic_win_hs[1]; fic_win_hs[1] = fic_win_sock_ev; }
    }
  }
  direct = nh;
  if (nh > FIC_WIN_WAIT_MAX) {
    void *more;
    direct = FIC_WIN_WAIT_MAX;
    if (fic_win_more_ev == NULL) fic_win_more_ev = fic_win_event();
    ResetEvent(fic_win_more_ev);
    for (i = direct - 1; i < nh; i++)                /* 0xC: WT_EXECUTEINWAITTHREAD | WT_EXECUTEONLYONCE */
      if (RegisterWaitForSingleObject(&fic_win_regs[nr], fic_win_hs[i], fic_win_pool_cb, NULL, 0xFFFFFFFFul, 0xC)) nr++;
      else { fflush(stdout); fprintf(stderr, "the program's loop cannot wait for %lu handles (error %lu)\n", (unsigned long)nh, GetLastError()); exit(1); }
    more = fic_win_more_ev;
    fic_win_hs[direct - 1] = more;
  }
  if (out && t > 0) end = fic_win_wait_now() + t;
  for (;;) {
    unsigned long ms = t < 0 ? 0xFFFFFFFFul : (unsigned long)t, w;
    int part = 0;                                    /* this wait is a part of the caller's */
    if (out) {
      double left = t < 0 ? FIC_WIN_OUT_MS + 1 : end - fic_win_wait_now();
      part = left > FIC_WIN_OUT_MS;
      ms = part ? FIC_WIN_OUT_MS : left <= 0 ? 0 : (unsigned long)left + 1;       /* rounded up: never early */
    }
    w = WaitForMultipleObjects((unsigned long)direct, fic_win_hs, 0, ms);
    if (w == 0xFFFFFFFFul) Sleep(1);                 /* a handle closed since the scan: the next scan says which */
    if (!part || w != 258) { r = fic_win_scan(n, 0); break; }                /* 258: WAIT_TIMEOUT */
    r = fic_win_scan(n, 1);                          /* 1: the wait may go on */
    if (r != 0) break;
  }
  for (i = 0; i < nr; i++) UnregisterWaitEx(fic_win_regs[i], (void *)(intptr_t)-1);         /* -1: also waits for a callback that runs */
  return r;
}
#endif /* _WIN32 */
#endif /* FIC_WIN_WAIT_H */
