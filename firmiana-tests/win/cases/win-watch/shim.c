/* WIN-B (firmiana-tests/win/loopcases.py): fmn_ffi_watch and fmn_post on both systems; each test prints the same on Linux and Windows.
 * A "signal" is a manual-reset event (Windows) or a pipe with one byte in it (Linux); the sockets are loopback TCP on both. */
#define _POSIX_C_SOURCE 200809L
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <errno.h>
#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
typedef intptr_t fd_t;
typedef HANDLE sig;
#define WATCH_SIG(s, cb, env) fmn_ffi_watch((intptr_t)(s), FMN_WATCH_HANDLE, POLLIN, cb, env)
#define WATCH_SOCK(s, ev, cb, env) fmn_ffi_watch((intptr_t)(s), FMN_WATCH_SOCKET, ev, cb, env)
#define BLOCKED() (WSAGetLastError() == WSAEWOULDBLOCK)
static sig sig_new(void) { return CreateEventA(NULL, TRUE, FALSE, NULL); }
static void sig_fire(sig s) { SetEvent(s); }
static void sig_close(sig s) { CloseHandle(s); }
static void net_init(void) { WSADATA d; WSAStartup(MAKEWORD(2, 2), &d); }
static void nonblock(SOCKET s) { u_long on = 1; ioctlsocket(s, FIONBIO, &on); }
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
typedef int fd_t;
typedef int SOCKET;
#define INVALID_SOCKET (-1)
#define closesocket close
typedef struct { int r, w; } sig;
#define WATCH_SIG(s, cb, env) fmn_ffi_watch((s).r, POLLIN, cb, env)
#define WATCH_SOCK(s, ev, cb, env) fmn_ffi_watch((s), ev, cb, env)
#define BLOCKED() (errno == EAGAIN || errno == EWOULDBLOCK)
static sig sig_new(void) { int p[2]; sig s; if (pipe(p) != 0) abort(); s.r = p[0]; s.w = p[1]; return s; }
static void sig_fire(sig s) { char c = 1; if (write(s.w, &c, 1) != 1) abort(); }
static void sig_close(sig s) { close(s.r); close(s.w); }
static void net_init(void) { }
static void nonblock(int s) { fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK); }
#endif
#include "fmn_ffi.h"

static void nap(int ms) { struct timespec t; t.tv_sec = ms / 1000; t.tv_nsec = (long)(ms % 1000) * 1000000L; nanosleep(&t, NULL); }
static void spawn(void *(*f)(void *), void *a) { pthread_t t; if (pthread_create(&t, NULL, f, a) != 0) abort(); pthread_detach(t); }

/* many n: n signals watched at once, set by a thread in a mixed order; succeeds with the sum of their numbers */
static sig *m_s;
static int *m_w;
static int64_t m_n, m_left, m_sum;
static fmn_ffi_pending m_pt;
static void m_cb(fd_t fd, int revents, void *env) {
  int64_t i = (int64_t)(intptr_t)env;
  (void)fd;
  if (!(revents & POLLIN)) { fmn_ffi_fail_int(m_pt, revents); return; }
  fmn_ffi_unwatch(m_w[i]);
  sig_close(m_s[i]);
  m_sum += i;
  if (--m_left == 0) { free(m_s); free(m_w); fmn_ffi_succeed_int(m_pt, m_sum); }
}
static void *m_run(void *a) {
  int64_t i, n = m_n;
  sig *s = (sig *)malloc((size_t)n * sizeof *s);       /* m_s goes with the last callback */
  (void)a;
  memcpy(s, m_s, (size_t)n * sizeof *s);
  for (i = 0; i < n; i++) { if (i % 32 == 0) nap(2); sig_fire(s[(i * 7919) % n]); }
  free(s);
  return NULL;
}
int w_many(int64_t n, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  int64_t i;
  (void)ok; (void)err;
  m_s = (sig *)malloc((size_t)n * sizeof *m_s); m_w = (int *)malloc((size_t)n * sizeof *m_w);
  m_n = m_left = n; m_sum = 0; m_pt = pt;
  for (i = 0; i < n; i++) { m_s[i] = sig_new(); m_w[i] = WATCH_SIG(m_s[i], m_cb, (void *)(intptr_t)i); if (m_w[i] <= 0) abort(); }
  spawn(m_run, NULL);
  return FMN_FFI_PENDING;
}

/* reuse n: n times, in one callback: unwatch, close, a new signal (Windows often gives it the same number), watch it */
static sig r_s;
static int r_w;
static int64_t r_left, r_n;
static fmn_ffi_pending r_pt;
static void *r_run(void *a) { (void)a; nap(1); sig_fire(r_s); return NULL; }
static void r_cb(fd_t fd, int revents, void *env) {
  (void)fd; (void)revents; (void)env;
  fmn_ffi_unwatch(r_w);
  sig_close(r_s);
  if (--r_left == 0) { fmn_ffi_succeed_int(r_pt, r_n); return; }
  r_s = sig_new();
  r_w = WATCH_SIG(r_s, r_cb, NULL);
  spawn(r_run, NULL);
}
int w_reuse(int64_t n, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  (void)ok; (void)err;
  r_n = r_left = n; r_pt = pt;
  r_s = sig_new(); r_w = WATCH_SIG(r_s, r_cb, NULL);
  spawn(r_run, NULL);
  return FMN_FFI_PENDING;
}

/* bad: what fmn_ffi_watch refuses, and a watched handle that is closed (POLLNVAL); succeeds with 1 */
static int b_w;
static fmn_ffi_pending b_pt;
static void b_cb(fd_t fd, int revents, void *env) { (void)fd; (void)env; fmn_ffi_unwatch(b_w); fmn_ffi_succeed_int(b_pt, revents == POLLNVAL); }
int w_bad(int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  sig s = sig_new();
  (void)ok;
#ifdef _WIN32
  if (fmn_ffi_watch(0, FMN_WATCH_HANDLE, POLLIN, b_cb, NULL) != -1 || fmn_ffi_watch(-1, FMN_WATCH_SOCKET, POLLIN, b_cb, NULL) != -1
      || fmn_ffi_watch((intptr_t)s, 2, POLLIN, b_cb, NULL) != -1 || fmn_ffi_watch((intptr_t)s, FMN_WATCH_HANDLE, POLLIN, NULL, NULL) != -1) { *err = 1; return 1; }
#else
  if (fmn_ffi_watch(-1, POLLIN, b_cb, NULL) != -1 || fmn_ffi_watch(s.r, POLLIN, NULL, NULL) != -1) { *err = 1; return 1; }
#endif
  b_pt = pt;
  b_w = WATCH_SIG(s, b_cb, NULL);
  sig_close(s);
  return FMN_FFI_PENDING;
}

/* sockets */
static SOCKET listener(struct sockaddr_in *a) {
  SOCKET l = socket(AF_INET, SOCK_STREAM, 0);
  socklen_t n = sizeof *a;
  memset(a, 0, sizeof *a);
  a->sin_family = AF_INET; a->sin_addr.s_addr = htonl(INADDR_LOOPBACK); a->sin_port = 0;
  if (l == INVALID_SOCKET || bind(l, (struct sockaddr *)a, sizeof *a) != 0 || listen(l, 200) != 0 || getsockname(l, (struct sockaddr *)a, &n) != 0) abort();
  return l;
}

/* echo n: n connections, their server sides watched; a thread sends 3 pieces on each and closes it; succeeds with the bytes got */
typedef struct { SOCKET c, s; int w; } conn;
static conn *e_c;
static int64_t e_n, e_left, e_bytes;
static fmn_ffi_pending e_pt;
static void e_cb(fd_t fd, int revents, void *env) {
  conn *c = (conn *)env;
  char b[64];
  (void)fd; (void)revents;
  for (;;) {
    int k = (int)recv(c->s, b, sizeof b, 0);
    if (k > 0) { e_bytes += k; continue; }
    if (k < 0 && BLOCKED()) return;
    break;
  }
  fmn_ffi_unwatch(c->w);
  closesocket(c->s);
  if (--e_left == 0) { free(e_c); fmn_ffi_succeed_int(e_pt, e_bytes); }
}
static void *e_run(void *a) {
  int64_t i, n = e_n;
  int r;
  SOCKET *s = (SOCKET *)a;
  for (r = 0; r < 3; r++) { for (i = 0; i < n; i++) if (send(s[i], "hello", 5, 0) != 5) abort(); nap(5); }
  for (i = 0; i < n; i++) closesocket(s[i]);
  free(s);
  return NULL;
}
int w_echo(int64_t n, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  struct sockaddr_in a;
  SOCKET l, *cs = (SOCKET *)malloc((size_t)n * sizeof *cs);
  int64_t i;
  (void)ok; (void)err;
  net_init();
  l = listener(&a);
  e_c = (conn *)malloc((size_t)n * sizeof *e_c); e_n = e_left = n; e_bytes = 0; e_pt = pt;
  for (i = 0; i < n; i++) {
    cs[i] = e_c[i].c = socket(AF_INET, SOCK_STREAM, 0);
    if (connect(e_c[i].c, (struct sockaddr *)&a, sizeof a) != 0) abort();
    e_c[i].s = accept(l, NULL, NULL);
    if (e_c[i].s == INVALID_SOCKET) abort();
    nonblock(e_c[i].s);
    e_c[i].w = WATCH_SOCK(e_c[i].s, POLLIN, e_cb, &e_c[i]);
  }
  closesocket(l);
  spawn(e_run, cs);
  return FMN_FFI_PENDING;
}

/* connect open: a connection made without waiting, watched for POLLOUT, and then, with the first watch still there, for POLLIN (two watches of
   one socket); open 1: to a listening socket that sends "x": 2 = writable, then readable; open 0: nobody listens: -1 = an error */
static SOCKET c_s, c_l;
static int c_w, c_w2, c_open;
static fmn_ffi_pending c_pt;
static void c_end(int64_t r) { fmn_ffi_unwatch(c_w); if (c_w2 > 0) fmn_ffi_unwatch(c_w2); closesocket(c_s); if (c_open) closesocket(c_l); fmn_ffi_succeed_int(c_pt, r); }
static void *c_run(void *a) { SOCKET s = accept(c_l, NULL, NULL); (void)a; nap(30); send(s, "x", 1, 0); closesocket(s); return NULL; }
static void c_in(fd_t fd, int revents, void *env) { char b; (void)fd; (void)env; (void)revents; if (recv(c_s, &b, 1, 0) == 1 && b == 'x') c_end(2); else if (!BLOCKED()) c_end(-2); }
static void c_out(fd_t fd, int revents, void *env) {
  int e = 0;
  socklen_t n = sizeof e;
  (void)fd; (void)env;
  getsockopt(c_s, SOL_SOCKET, SO_ERROR, (char *)&e, &n);
  if (e != 0 || (revents & (POLLERR | POLLHUP))) { c_end(-1); return; }
  if (c_w2 == 0) c_w2 = WATCH_SOCK(c_s, POLLIN, c_in, NULL);
  else { fmn_ffi_unwatch(c_w); c_w = 0; }              /* still writable on the next turn (level triggered): this watch ends, the other stays */
}
int w_connect(int64_t open, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  struct sockaddr_in a;
  (void)err;
  net_init();
  c_l = listener(&a); c_open = open != 0; c_pt = pt; c_w2 = 0;
  if (!c_open) closesocket(c_l);
  c_s = socket(AF_INET, SOCK_STREAM, 0);
  nonblock(c_s);
  if (connect(c_s, (struct sockaddr *)&a, sizeof a) != 0 && !BLOCKED() && errno != EINPROGRESS) { closesocket(c_s); *ok = -1; return 0; }
  if (c_open) spawn(c_run, NULL);
  c_w = WATCH_SOCK(c_s, POLLOUT, c_out, NULL);
  return FMN_FFI_PENDING;
}

/* full: sends while poll says that the socket is writable, and never when it is not, so no send fails; then waits for POLLOUT. A thread reads
   everything, from ms on. keep 0: the watch begins when the socket is full; keep 1: it begins before, and its first callback fills the socket
   (Wine gives FD_WRITE after each new WSAEventSelect, so only this form waits for ever there without the fix; Windows: both). Succeeds with 1; 2: a send failed, so this was not the case to test (Windows then gives FD_WRITE); < 0: wrong */
static SOCKET f_a, f_b;
static int f_w, f_failed, f_out, f_full;
static int64_t f_ms, f_sent;
static fmn_ffi_pending f_pt;
static int writable(SOCKET s) {
  struct pollfd p;
  p.fd = s; p.events = POLLOUT; p.revents = 0;
#ifdef _WIN32
  return WSAPoll(&p, 1, 0) > 0;
#else
  return poll(&p, 1, 0) > 0;
#endif
}
static void *f_run(void *a) {
  static char b[65536];
  int64_t got = 0;
  int k;
  (void)a;
  nap((int)f_ms);
  while ((k = (int)recv(f_b, b, sizeof b, 0)) > 0) got += k;
  closesocket(f_b);
  fmn_ffi_succeed_int(f_pt, got != f_sent ? -2 : !f_out ? -3 : f_failed ? 2 : 1);
  return NULL;
}
static int f_fill(void) {                             /* 0: it is never full */
  static char b[16384];
  int k;
  for (;;) {
    if (!writable(f_a)) { nap(20); if (!writable(f_a)) break; }        /* still full when the peer's side has taken what it can */
    k = (int)send(f_a, b, sizeof b, 0);
    if (k < 0) { if (!BLOCKED()) abort(); f_failed = 1; break; }
    f_sent += k;
    if (f_sent > 256 << 20) return 0;
  }
  f_full = 1;
  spawn(f_run, NULL);
  return 1;
}
static void f_cb(fd_t fd, int revents, void *env) {
  (void)fd; (void)env;
  if (!f_full) { if (!f_fill()) { fmn_ffi_unwatch(f_w); closesocket(f_a); closesocket(f_b); fmn_ffi_succeed_int(f_pt, -1); } return; }
  f_out = (revents & POLLOUT) != 0;
  fmn_ffi_unwatch(f_w);
  closesocket(f_a);
}
int w_full(int64_t keep, int64_t ms, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  struct sockaddr_in a;
  SOCKET l;
  int size = 65536;
  (void)err;
  net_init();
  l = listener(&a);
  f_a = socket(AF_INET, SOCK_STREAM, 0);
  setsockopt(f_a, SOL_SOCKET, SO_SNDBUF, (const char *)&size, sizeof size);
  if (connect(f_a, (struct sockaddr *)&a, sizeof a) != 0) abort();
  f_b = accept(l, NULL, NULL);
  if (f_b == INVALID_SOCKET) abort();
  closesocket(l);
  nonblock(f_a);
  f_ms = ms; f_sent = 0; f_failed = f_out = f_full = 0; f_pt = pt;
  if (!keep && !f_fill()) { closesocket(f_a); closesocket(f_b); *ok = -1; return 0; }
  f_w = WATCH_SOCK(f_a, POLLOUT, f_cb, NULL);
  return FMN_FFI_PENDING;
}

/* post n: 4 threads post n functions each; every one runs on the program's thread; succeeds with their number */
static int64_t p_n, p_count, p_wrong;
static pthread_t p_main;
static fmn_ffi_pending p_pt;
static void p_fn(void *env) {
  (void)env;
  if (!pthread_equal(pthread_self(), p_main)) p_wrong++;
  if (++p_count == 4 * p_n) fmn_ffi_succeed_int(p_pt, p_wrong != 0 ? -p_wrong : p_count);
}
static void *p_run(void *a) { int64_t i; for (i = 0; i < p_n; i++) { if (i % 100 == 99) nap(1); if (fmn_post(p_fn, a) != 0) abort(); } return NULL; }
int w_post(int64_t n, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  int i;
  (void)ok; (void)err;
  p_n = n; p_count = p_wrong = 0; p_main = pthread_self(); p_pt = pt;
  for (i = 0; i < 4; i++) spawn(p_run, NULL);
  return FMN_FFI_PENDING;
}

/* slow ms v: v after ms of real time, from a thread */
typedef struct { int64_t ms, v; fmn_ffi_pending pt; } slow;
static void *s_run(void *a) { slow s = *(slow *)a; free(a); nap((int)s.ms); fmn_ffi_succeed_int(s.pt, s.v); return NULL; }
int w_slow(int64_t ms, int64_t v, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  slow *s = (slow *)malloc(sizeof *s);
  (void)ok; (void)err;
  s->ms = ms; s->v = v; s->pt = pt;
  spawn(s_run, s);
  return FMN_FFI_PENDING;
}
