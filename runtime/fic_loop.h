/* fic_loop.h -- Ficus IO-c (docs/IO-DESIGN.md IO-D10; E3-PORTS-DESIGN D14): the wait of the event loop. Emitted before the scheduler
 * in a program that has an asynchronous extern task (FFI-e2, runtime/fic_ffi_async.h; Console's reads) or whose runner reads stdin
 * lines for `port input` (runtime/fic_runner_input.h); that program's fic_sched.h gets the hooks of Ficus.Mono.Loop.patchSched. Every other
 * program keeps the timer loop of fic_sched.h (nanosleep), so its C text is unchanged.
 *
 *   fic_post (any thread): a mutex protected FIFO plus a self pipe (the wake fd; eventfd is Linux only). The posted function runs on
 *     the loop thread, in the order of the posts, at the top of a later turn (fic_loop_drain), outside every step; it may call
 *     fic_port_send and complete extern tasks. One byte is written per non empty period of the queue: the drain empties the queue and
 *     the pipe under the lock, so a post after the drain writes a new byte and no wakeup is lost.
 *   fic_loop_watch(fd, events, cb, env) (loop thread): cb(fd, revents, env) runs on the loop thread when poll reports the fd (POLLIN;
 *     POLLHUP, POLLERR and POLLNVAL are reported whatever was asked), after the wait, outside every step. The watch stays until
 *     fic_loop_unwatch(id) (also from inside its own callback or another one; a watch removed in the round of a poll is not called).
 *     The fd is never set O_NONBLOCK (IO-D10: it is a property of the file description shared with the shell): after POLLIN one read
 *     of a pipe or terminal does not block; a regular file is always ready.
 *   fic_loop_holds: the host thread work the loop waits for (FFI-e2's pending tokens, except those that wait on a watched fd: a stdin
 *     read). Holds and watches keep the loop running after the last timer (fic_loop_busy).
 *   fic_loop_wait(ms): flush stdout, then poll the wake fd and the watched fds for at most ms (< 0: no limit), and run the callbacks of
 *     the ready fds; the number of callbacks run.
 *
 * FIC_TIME (the virtual clock, D-fx-7), a split rule (Ficus.Mono.Loop.patchSched):
 *   - watched fds (stdin): before the clock moves, input that is ready is taken (poll with timeout 0); the clock does not wait for
 *     input that is not there yet. Deterministic when the input is supplied up front (a file, a here-string, a pipe written and
 *     closed before the start); a live slow producer is not deterministic under FIC_TIME.
 *   - host thread completions (a pending token that is a hold): the clock does not move while one is pending; the loop waits for the
 *     completion and applies it first. A timer racing a host thread completion therefore fires after it, under FIC_TIME.
 *
 * WASI (no threads, no pipe): fic_post only queues (no lock, no wake fd); the wait polls the watched fds, or sleeps.
 *
 * Windows (WIN-B): an event in place of the pipe, and a watch is of a handle of some kind in place of an fd (fic_win_loop.h, emitted
 * before this file); fic_win_poll (fic_win_wait.h, after it) is the poll of the wait. */
#ifndef FIC_LOOP_H
#define FIC_LOOP_H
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

typedef struct fic_post_item { void (*fn)(void *); void *env; struct fic_post_item *next; } fic_post_item;
static fic_post_item *fic_post_head, *fic_post_tail;
#ifdef _WIN32
__declspec(dllimport) void __stdcall AcquireSRWLockExclusive(void *);
__declspec(dllimport) void __stdcall ReleaseSRWLockExclusive(void *);
static void *fic_post_mu;                          /* an SRWLOCK: one word, 0 at the start */
#define FIC_POST_INIT() fic_post_init()
#define FIC_POST_LOCK() AcquireSRWLockExclusive(&fic_post_mu)
#define FIC_POST_UNLOCK() ReleaseSRWLockExclusive(&fic_post_mu)
#elif !defined(__wasi__)
static pthread_mutex_t fic_post_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t fic_post_once = PTHREAD_ONCE_INIT;
static int fic_post_fd[2] = { -1, -1 };

static void fic_post_init(void) {
  int i;
  if (pipe(fic_post_fd) != 0) { perror("fic_post: pipe"); abort(); }
  for (i = 0; i < 2; i++) {
    fcntl(fic_post_fd[i], F_SETFL, fcntl(fic_post_fd[i], F_GETFL) | O_NONBLOCK);
    fcntl(fic_post_fd[i], F_SETFD, FD_CLOEXEC);
  }
}
#define FIC_POST_INIT() pthread_once(&fic_post_once, fic_post_init)
#define FIC_POST_LOCK() pthread_mutex_lock(&fic_post_mu)
#define FIC_POST_UNLOCK() pthread_mutex_unlock(&fic_post_mu)
#else
#define FIC_POST_INIT() ((void)0)
#define FIC_POST_LOCK() ((void)0)
#define FIC_POST_UNLOCK() ((void)0)
#endif

/* runs fn(env) on the loop thread, in the order of the posts, at the top of a later turn; any thread; 0, or -1 (no memory) */
int fic_post(void (*fn)(void *env), void *env) {
  fic_post_item *it = (fic_post_item *)malloc(sizeof *it);
  int wake;
  if (it == NULL) return -1;
  it->fn = fn; it->env = env; it->next = NULL;
  FIC_POST_INIT();
  FIC_POST_LOCK();
  wake = fic_post_head == NULL;                    /* one byte per non empty period: the drain empties both under the lock */
  if (fic_post_tail != NULL) fic_post_tail->next = it; else fic_post_head = it;
  fic_post_tail = it;
#ifdef _WIN32
  if (wake) SetEvent(fic_post_ev);
#elif !defined(__wasi__)
  if (wake) { char c = 1; while (write(fic_post_fd[1], &c, 1) < 0 && errno == EINTR) {} }
#else
  (void)wake;
#endif
  FIC_POST_UNLOCK();
  return 0;
}

/* the loop: runs what was posted (1 if anything ran) */
static int fic_loop_drain(void) {
  fic_post_item *it;
  FIC_POST_INIT();
  FIC_POST_LOCK();
  it = fic_post_head;
  fic_post_head = fic_post_tail = NULL;
#ifdef _WIN32
  ResetEvent(fic_post_ev);
#elif !defined(__wasi__)
  { char buf[64]; while (read(fic_post_fd[0], buf, sizeof buf) > 0) {} }
#endif
  FIC_POST_UNLOCK();
  if (it == NULL) return 0;
  while (it != NULL) {
    fic_post_item *next = it->next;
    it->fn(it->env);
    free(it);
    it = next;
  }
  return 1;
}

/* ---- the watched fds (loop thread) ---- */

#ifdef _WIN32
typedef intptr_t fic_loop_fd;                      /* a SOCKET, a HANDLE, or 0: stdin (kind) */
typedef void (*fic_loop_fn)(intptr_t handle, int revents, void *env);
typedef struct { int id; fic_loop_fd fd; short events; fic_loop_fn cb; void *env; int kind, sel; } fic_loop_w;     /* sel: fic_win_wait.h */
static void (*fic_loop_sock_gone)(uintptr_t s);    /* fic_win_wait.h's, once a socket was waited for */
static void (*fic_loop_sock_told)(uintptr_t s);    /* the same, once a connection was refused (WIN-C) */
static int fic_win_poll(size_t n, int t);
#define fic_loop_read0(fd, p, n) ((void)(fd), fic_win_in_read((p), (n)))     /* the read of fd 0 after its POLLIN */
#else
typedef int fic_loop_fd;
typedef void (*fic_loop_fn)(int fd, int revents, void *env);
typedef struct { int id, fd; short events; fic_loop_fn cb; void *env; } fic_loop_w;
#define fic_loop_read0(fd, p, n) read((fd), (p), (n))
#endif
static fic_loop_w *fic_loop_ws;
static size_t fic_loop_nw, fic_loop_capw;
static int fic_loop_next_id = 1;
static size_t fic_loop_holds;                      /* host thread work pending (FFI-e2's tokens that are not on a watched fd) */
static size_t fic_loop_waits;                      /* FFI-hold: tokens that wait on the program (fic_ffi_no_hold): they keep the loop running, not the clock */
static struct pollfd *fic_loop_pf;                  /* the poll set of a wait: [wake fd] + one per watch */
static int *fic_loop_pf_id;
static size_t fic_loop_pf_cap;
static void (*fic_loop_at_end[4])(void);            /* run by the teardown (the stdin buffer) */

/* a watch of fd (POLLIN, POLLOUT); its id (> 0), or -1 (no memory). Windows: of stdin; fic_ffi_loop.h then sets another kind */
static FIC_UNUSED int fic_loop_watch(fic_loop_fd fd, int events, fic_loop_fn cb, void *env) {
  if (fic_loop_nw == fic_loop_capw) {
    size_t cap = fic_loop_capw == 0 ? 4 : fic_loop_capw * 2;
    fic_loop_w *t = (fic_loop_w *)realloc(fic_loop_ws, cap * sizeof *t);
    if (t == NULL) return -1;
    fic_loop_ws = t; fic_loop_capw = cap;
  }
  if (fic_loop_next_id <= 0) fic_loop_next_id = 1;
  fic_loop_ws[fic_loop_nw].id = fic_loop_next_id++;
  fic_loop_ws[fic_loop_nw].fd = fd; fic_loop_ws[fic_loop_nw].events = (short)events;
  fic_loop_ws[fic_loop_nw].cb = cb; fic_loop_ws[fic_loop_nw].env = env;
#ifdef _WIN32
  fic_loop_ws[fic_loop_nw].kind = FIC_LOOP_STDIN; fic_loop_ws[fic_loop_nw].sel = 0;
#endif
  return fic_loop_ws[fic_loop_nw++].id;
}

/* the watch ends (an id that is not watched: nothing) */
static FIC_UNUSED void fic_loop_unwatch(int id) {
  size_t i;
  for (i = 0; i < fic_loop_nw; i++)
    if (fic_loop_ws[i].id == id) {
#ifdef _WIN32
      fic_loop_w gone = fic_loop_ws[i];
#endif
      memmove(&fic_loop_ws[i], &fic_loop_ws[i + 1], (fic_loop_nw - i - 1) * sizeof *fic_loop_ws);
      fic_loop_nw--;
#ifdef _WIN32
      if (gone.kind == FIC_WATCH_SOCKET && gone.sel) fic_loop_sock_gone((uintptr_t)gone.fd);
#endif
      return;
    }
}

static fic_loop_w *fic_loop_find(int id) {
  size_t i;
  for (i = 0; i < fic_loop_nw; i++) if (fic_loop_ws[i].id == id) return &fic_loop_ws[i];
  return NULL;
}

/* a function the teardown runs (at most 4; loop thread) */
static FIC_UNUSED void fic_loop_on_teardown(void (*fn)(void)) {
  int i;
  for (i = 0; i < 4; i++) { if (fic_loop_at_end[i] == fn) return; if (fic_loop_at_end[i] == NULL) { fic_loop_at_end[i] = fn; return; } }
  abort();
}

/* the loop goes on after its last timer: a source outside the program is pending */
static int fic_loop_busy(void) { return fic_loop_holds != 0 || fic_loop_waits != 0 || fic_loop_nw != 0; }

/* the loop: flush stdout, wait ms (< 0: no limit) for a post or a watched fd, then run the callbacks of the ready fds */
static FIC_UNUSED int fic_loop_wait(double ms) {
  size_t n = 0, i;
  int t, r, ran = 0;
  FIC_POST_INIT();
  fflush(stdout);
  if (fic_loop_pf_cap < fic_loop_nw + 1) {
    size_t cap = fic_loop_nw + 1 < 8 ? 8 : (fic_loop_nw + 1) * 2;
    struct pollfd *p = (struct pollfd *)realloc(fic_loop_pf, cap * sizeof *p);
    int *q;
    if (p == NULL) abort();
    fic_loop_pf = p;
    q = (int *)realloc(fic_loop_pf_id, cap * sizeof *q);
    if (q == NULL) abort();
    fic_loop_pf_id = q; fic_loop_pf_cap = cap;
  }
#ifdef _WIN32
  fic_loop_pf[n].fd = (uintptr_t)fic_post_ev; fic_loop_pf[n].events = POLLIN; fic_loop_pf[n].revents = 0; fic_loop_pf_id[n++] = 0;
#elif !defined(__wasi__)
  fic_loop_pf[n].fd = fic_post_fd[0]; fic_loop_pf[n].events = POLLIN; fic_loop_pf[n].revents = 0; fic_loop_pf_id[n++] = 0;
#endif
  for (i = 0; i < fic_loop_nw; i++) {
#ifdef _WIN32
    fic_loop_pf[n].fd = (uintptr_t)fic_loop_ws[i].fd;
#else
    fic_loop_pf[n].fd = fic_loop_ws[i].fd;
#endif
    fic_loop_pf[n].events = fic_loop_ws[i].events; fic_loop_pf[n].revents = 0;
    fic_loop_pf_id[n++] = fic_loop_ws[i].id;
  }
  t = ms < 0 ? -1 : ms >= 2147483647.0 ? 2147483647 : (int)ms + ((double)(int)ms < ms ? 1 : 0);   /* rounded up: never early */
#ifdef __wasi__
  if (n == 0 && t < 0) return 0;                    /* nothing can wake a WASI program that waits for nothing */
#endif
#ifdef _WIN32
  r = fic_win_poll(n, t);
#else
  r = poll(n == 0 ? NULL : fic_loop_pf, (nfds_t)n, t);
#endif
  if (r <= 0) return 0;                              /* the time is over, or EINTR (the caller loops) */
  for (i = 0; i < n; i++) {
    fic_loop_w *w;
    if (fic_loop_pf_id[i] == 0 || fic_loop_pf[i].revents == 0) continue;
    w = fic_loop_find(fic_loop_pf_id[i]);            /* removed by an earlier callback of this round: not called */
#ifdef _WIN32
    if (w != NULL && w->kind == FIC_WATCH_SOCKET && fic_loop_sock_told != NULL) fic_loop_sock_told((uintptr_t)w->fd);
#endif
    if (w != NULL) { w->cb(w->fd, fic_loop_pf[i].revents, w->env); ran++; }
  }
  return ran;
}

/* the teardown: the watches end, the memory of the loop is freed (posted work was drained by the caller) */
static FIC_UNUSED void fic_loop_teardown(void) {
  int i;
  for (i = 0; i < 4; i++) if (fic_loop_at_end[i] != NULL) { void (*fn)(void) = fic_loop_at_end[i]; fic_loop_at_end[i] = NULL; fn(); }
  free(fic_loop_ws); fic_loop_ws = NULL; fic_loop_nw = fic_loop_capw = 0;
  free(fic_loop_pf); fic_loop_pf = NULL;
  free(fic_loop_pf_id); fic_loop_pf_id = NULL; fic_loop_pf_cap = 0;
}

#endif /* FIC_LOOP_H */
