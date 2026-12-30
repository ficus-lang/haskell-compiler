/* fmn_loop.h -- Firmiana IO-c (docs/IO-DESIGN.md IO-D10; E3-PORTS-DESIGN D14): the wait of the event loop. Emitted before the scheduler
 * in a program that has an asynchronous extern task (FFI-e2, runtime/fmn_ffi_async.h; Console's reads) or whose runner reads stdin
 * lines for `port input` (runtime/fmn_runner_input.h); that program's fmn_sched.h gets the hooks of Firmiana.Mono.Loop.patchSched. Every other
 * program keeps the timer loop of fmn_sched.h (nanosleep), so its C text is unchanged.
 *
 *   fmn_post (any thread): a mutex protected FIFO plus a self pipe (the wake fd; eventfd is Linux only). The posted function runs on
 *     the loop thread, in the order of the posts, at the top of a later turn (fmn_loop_drain), outside every step; it may call
 *     fmn_port_send and complete extern tasks. One byte is written per non empty period of the queue: the drain empties the queue and
 *     the pipe under the lock, so a post after the drain writes a new byte and no wakeup is lost.
 *   fmn_loop_watch(fd, events, cb, env) (loop thread): cb(fd, revents, env) runs on the loop thread when poll reports the fd (POLLIN;
 *     POLLHUP, POLLERR and POLLNVAL are reported whatever was asked), after the wait, outside every step. The watch stays until
 *     fmn_loop_unwatch(id) (also from inside its own callback or another one; a watch removed in the round of a poll is not called).
 *     The fd is never set O_NONBLOCK (IO-D10: it is a property of the file description shared with the shell): after POLLIN one read
 *     of a pipe or terminal does not block; a regular file is always ready.
 *   fmn_loop_holds: the host thread work the loop waits for (FFI-e2's pending tokens, except those that wait on a watched fd: a stdin
 *     read). Holds and watches keep the loop running after the last timer (fmn_loop_busy).
 *   fmn_loop_wait(ms): flush stdout, then poll the wake fd and the watched fds for at most ms (< 0: no limit), and run the callbacks of
 *     the ready fds; the number of callbacks run.
 *
 * FMN_TIME (the virtual clock, D-fx-7), a split rule (Firmiana.Mono.Loop.patchSched):
 *   - watched fds (stdin): before the clock moves, input that is ready is taken (poll with timeout 0); the clock does not wait for
 *     input that is not there yet. Deterministic when the input is supplied up front (a file, a here-string, a pipe written and
 *     closed before the start); a live slow producer is not deterministic under FMN_TIME.
 *   - host thread completions (a pending token that is a hold): the clock does not move while one is pending; the loop waits for the
 *     completion and applies it first. A timer racing a host thread completion therefore fires after it, under FMN_TIME.
 *
 * WASI (no threads, no pipe): fmn_post only queues (no lock, no wake fd); the wait polls the watched fds, or sleeps.
 *
 * Windows (WIN-B): an event in place of the pipe, and a watch is of a handle of some kind in place of an fd (fmn_win_loop.h, emitted
 * before this file); fmn_win_poll (fmn_win_wait.h, after it) is the poll of the wait. */
#ifndef FMN_LOOP_H
#define FMN_LOOP_H
#include <errno.h>
#ifndef _WIN32
#include <poll.h>
#endif
#include <unistd.h>
#if !defined(__wasi__) && !defined(_WIN32)
#include <fcntl.h>
#include <pthread.h>
#endif

/* ---- the post queue (thread safe) ---- */

typedef struct fmn_post_item { void (*fn)(void *); void *env; struct fmn_post_item *next; } fmn_post_item;
static fmn_post_item *fmn_post_head, *fmn_post_tail;
#ifdef _WIN32
__declspec(dllimport) void __stdcall AcquireSRWLockExclusive(void *);
__declspec(dllimport) void __stdcall ReleaseSRWLockExclusive(void *);
static void *fmn_post_mu;                          /* an SRWLOCK: one word, 0 at the start */
#define FMN_POST_INIT() fmn_post_init()
#define FMN_POST_LOCK() AcquireSRWLockExclusive(&fmn_post_mu)
#define FMN_POST_UNLOCK() ReleaseSRWLockExclusive(&fmn_post_mu)
#elif !defined(__wasi__)
static pthread_mutex_t fmn_post_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t fmn_post_once = PTHREAD_ONCE_INIT;
static int fmn_post_fd[2] = { -1, -1 };

static void fmn_post_init(void) {
  int i;
  if (pipe(fmn_post_fd) != 0) { char m[160]; snprintf(m, sizeof m, "Firmiana: the system gave the program no pipe: %s\n", strerror(errno)); fmn_stop(m); }
  for (i = 0; i < 2; i++) {
    fcntl(fmn_post_fd[i], F_SETFL, fcntl(fmn_post_fd[i], F_GETFL) | O_NONBLOCK);
    fcntl(fmn_post_fd[i], F_SETFD, FD_CLOEXEC);
  }
}
#define FMN_POST_INIT() pthread_once(&fmn_post_once, fmn_post_init)
#define FMN_POST_LOCK() pthread_mutex_lock(&fmn_post_mu)
#define FMN_POST_UNLOCK() pthread_mutex_unlock(&fmn_post_mu)
#else
#define FMN_POST_INIT() ((void)0)
#define FMN_POST_LOCK() ((void)0)
#define FMN_POST_UNLOCK() ((void)0)
#endif

/* runs fn(env) on the loop thread, in the order of the posts, at the top of a later turn; any thread; 0, or -1 (no memory) */
int fmn_post(void (*fn)(void *env), void *env) {
  fmn_post_item *it = (fmn_post_item *)malloc(sizeof *it);
  int wake;
  if (it == NULL) return -1;
  it->fn = fn; it->env = env; it->next = NULL;
  FMN_POST_INIT();
  FMN_POST_LOCK();
  wake = fmn_post_head == NULL;                    /* one byte per non empty period: the drain empties both under the lock */
  if (fmn_post_tail != NULL) fmn_post_tail->next = it; else fmn_post_head = it;
  fmn_post_tail = it;
#ifdef _WIN32
  if (wake) SetEvent(fmn_post_ev);
#elif !defined(__wasi__)
  if (wake) { char c = 1; while (write(fmn_post_fd[1], &c, 1) < 0 && errno == EINTR) {} }
#else
  (void)wake;
#endif
  FMN_POST_UNLOCK();
  return 0;
}

/* the loop: runs what was posted (1 if anything ran) */
static int fmn_loop_drain(void) {
  fmn_post_item *it;
  FMN_POST_INIT();
  FMN_POST_LOCK();
  it = fmn_post_head;
  fmn_post_head = fmn_post_tail = NULL;
#ifdef _WIN32
  ResetEvent(fmn_post_ev);
#elif !defined(__wasi__)
  { char buf[64]; while (read(fmn_post_fd[0], buf, sizeof buf) > 0) {} }
#endif
  FMN_POST_UNLOCK();
  if (it == NULL) return 0;
  while (it != NULL) {
    fmn_post_item *next = it->next;
    it->fn(it->env);
    free(it);
    it = next;
  }
  return 1;
}

/* ---- the watched fds (loop thread) ---- */

#ifdef _WIN32
typedef intptr_t fmn_loop_fd;                      /* a SOCKET, a HANDLE, or 0: stdin (kind) */
typedef void (*fmn_loop_fn)(intptr_t handle, int revents, void *env);
typedef struct { int id; fmn_loop_fd fd; short events; fmn_loop_fn cb; void *env; int kind, sel; } fmn_loop_w;     /* sel: fmn_win_wait.h */
static void (*fmn_loop_sock_gone)(uintptr_t s);    /* fmn_win_wait.h's, once a socket was waited for */
static void (*fmn_loop_sock_told)(uintptr_t s);    /* the same, once a connection was refused (WIN-C) */
static int fmn_win_poll(size_t n, int t);
#define fmn_loop_read0(fd, p, n) ((void)(fd), fmn_win_in_read((p), (n)))     /* the read of fd 0 after its POLLIN */
#else
typedef int fmn_loop_fd;
typedef void (*fmn_loop_fn)(int fd, int revents, void *env);
typedef struct { int id, fd; short events; fmn_loop_fn cb; void *env; } fmn_loop_w;
#define fmn_loop_read0(fd, p, n) read((fd), (p), (n))
#endif
static fmn_loop_w *fmn_loop_ws;
static size_t fmn_loop_nw, fmn_loop_capw;
static int fmn_loop_next_id = 1;
static size_t fmn_loop_holds;                      /* host thread work pending (FFI-e2's tokens that are not on a watched fd) */
static size_t fmn_loop_waits;                      /* FFI-hold: tokens that wait on the program (fmn_ffi_no_hold): they keep the loop running, not the clock */
static struct pollfd *fmn_loop_pf;                  /* the poll set of a wait: [wake fd] + one per watch */
static int *fmn_loop_pf_id;
static size_t fmn_loop_pf_cap;
static void (*fmn_loop_at_end[4])(void);            /* run by the teardown (the stdin buffer) */

/* a watch of fd (POLLIN, POLLOUT); its id (> 0), or -1 (no memory). Windows: of stdin; fmn_ffi_loop.h then sets another kind */
static FMN_UNUSED int fmn_loop_watch(fmn_loop_fd fd, int events, fmn_loop_fn cb, void *env) {
  if (fmn_loop_nw == fmn_loop_capw) {
    size_t cap = fmn_loop_capw == 0 ? 4 : fmn_loop_capw * 2;
    fmn_loop_w *t = (fmn_loop_w *)realloc(fmn_loop_ws, cap * sizeof *t);
    if (t == NULL) return -1;
    fmn_loop_ws = t; fmn_loop_capw = cap;
  }
  if (fmn_loop_next_id <= 0) fmn_loop_next_id = 1;
  fmn_loop_ws[fmn_loop_nw].id = fmn_loop_next_id++;
  fmn_loop_ws[fmn_loop_nw].fd = fd; fmn_loop_ws[fmn_loop_nw].events = (short)events;
  fmn_loop_ws[fmn_loop_nw].cb = cb; fmn_loop_ws[fmn_loop_nw].env = env;
#ifdef _WIN32
  fmn_loop_ws[fmn_loop_nw].kind = FMN_LOOP_STDIN; fmn_loop_ws[fmn_loop_nw].sel = 0;
#endif
  return fmn_loop_ws[fmn_loop_nw++].id;
}

/* the watch ends (an id that is not watched: nothing) */
static FMN_UNUSED void fmn_loop_unwatch(int id) {
  size_t i;
  for (i = 0; i < fmn_loop_nw; i++)
    if (fmn_loop_ws[i].id == id) {
#ifdef _WIN32
      fmn_loop_w gone = fmn_loop_ws[i];
#endif
      memmove(&fmn_loop_ws[i], &fmn_loop_ws[i + 1], (fmn_loop_nw - i - 1) * sizeof *fmn_loop_ws);
      fmn_loop_nw--;
#ifdef _WIN32
      if (gone.kind == FMN_WATCH_SOCKET && gone.sel) fmn_loop_sock_gone((uintptr_t)gone.fd);
#endif
      return;
    }
}

static fmn_loop_w *fmn_loop_find(int id) {
  size_t i;
  for (i = 0; i < fmn_loop_nw; i++) if (fmn_loop_ws[i].id == id) return &fmn_loop_ws[i];
  return NULL;
}

/* a function the teardown runs (at most 4; loop thread) */
static FMN_UNUSED void fmn_loop_on_teardown(void (*fn)(void)) {
  int i;
  for (i = 0; i < 4; i++) { if (fmn_loop_at_end[i] == fn) return; if (fmn_loop_at_end[i] == NULL) { fmn_loop_at_end[i] = fn; return; } }
  abort();
}

/* the loop goes on after its last timer: a source outside the program is pending */
static int fmn_loop_busy(void) { return fmn_loop_holds != 0 || fmn_loop_waits != 0 || fmn_loop_nw != 0; }

/* the loop: flush stdout, wait ms (< 0: no limit) for a post or a watched fd, then run the callbacks of the ready fds */
static FMN_UNUSED int fmn_loop_wait(double ms) {
  size_t n = 0, i;
  int t, r, ran = 0;
  FMN_POST_INIT();
  fflush(stdout);
  if (fmn_loop_pf_cap < fmn_loop_nw + 1) {
    size_t cap = fmn_loop_nw + 1 < 8 ? 8 : (fmn_loop_nw + 1) * 2;
    struct pollfd *p = (struct pollfd *)realloc(fmn_loop_pf, cap * sizeof *p);
    int *q;
    if (p == NULL) fmn_oom();
    fmn_loop_pf = p;
    q = (int *)realloc(fmn_loop_pf_id, cap * sizeof *q);
    if (q == NULL) fmn_oom();
    fmn_loop_pf_id = q; fmn_loop_pf_cap = cap;
  }
#ifdef _WIN32
  fmn_loop_pf[n].fd = (uintptr_t)fmn_post_ev; fmn_loop_pf[n].events = POLLIN; fmn_loop_pf[n].revents = 0; fmn_loop_pf_id[n++] = 0;
#elif !defined(__wasi__)
  fmn_loop_pf[n].fd = fmn_post_fd[0]; fmn_loop_pf[n].events = POLLIN; fmn_loop_pf[n].revents = 0; fmn_loop_pf_id[n++] = 0;
#endif
  for (i = 0; i < fmn_loop_nw; i++) {
#ifdef _WIN32
    fmn_loop_pf[n].fd = (uintptr_t)fmn_loop_ws[i].fd;
#else
    fmn_loop_pf[n].fd = fmn_loop_ws[i].fd;
#endif
    fmn_loop_pf[n].events = fmn_loop_ws[i].events; fmn_loop_pf[n].revents = 0;
    fmn_loop_pf_id[n++] = fmn_loop_ws[i].id;
  }
  t = ms < 0 ? -1 : ms >= 2147483647.0 ? 2147483647 : (int)ms + ((double)(int)ms < ms ? 1 : 0);   /* rounded up: never early */
#ifdef __wasi__
  if (n == 0 && t < 0) return 0;                    /* nothing can wake a WASI program that waits for nothing */
#endif
#ifdef _WIN32
  r = fmn_win_poll(n, t);
#else
  r = poll(n == 0 ? NULL : fmn_loop_pf, (nfds_t)n, t);
#endif
  if (r <= 0) return 0;                              /* the time is over, or EINTR (the caller loops) */
  for (i = 0; i < n; i++) {
    fmn_loop_w *w;
    if (fmn_loop_pf_id[i] == 0 || fmn_loop_pf[i].revents == 0) continue;
    w = fmn_loop_find(fmn_loop_pf_id[i]);            /* removed by an earlier callback of this round: not called */
#ifdef _WIN32
    if (w != NULL && w->kind == FMN_WATCH_SOCKET && fmn_loop_sock_told != NULL) fmn_loop_sock_told((uintptr_t)w->fd);
#endif
    if (w != NULL) { w->cb(w->fd, fmn_loop_pf[i].revents, w->env); ran++; }
  }
  return ran;
}

/* the teardown: the watches end, the memory of the loop is freed (posted work was drained by the caller) */
static FMN_UNUSED void fmn_loop_teardown(void) {
  int i;
  for (i = 0; i < 4; i++) if (fmn_loop_at_end[i] != NULL) { void (*fn)(void) = fmn_loop_at_end[i]; fmn_loop_at_end[i] = NULL; fn(); }
  free(fmn_loop_ws); fmn_loop_ws = NULL; fmn_loop_nw = fmn_loop_capw = 0;
  free(fmn_loop_pf); fmn_loop_pf = NULL;
  free(fmn_loop_pf_id); fmn_loop_pf_id = NULL; fmn_loop_pf_cap = 0;
}

#endif /* FMN_LOOP_H */
