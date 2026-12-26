/* WIN-C (firmiana-tests/win/loopcases.py): refused connections, for fmn_ffi_watch on both systems (the start of this file is win-watch's). */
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


static SOCKET listener(struct sockaddr_in *a) {
  SOCKET l = socket(AF_INET, SOCK_STREAM, 0);
  socklen_t n = sizeof *a;
  memset(a, 0, sizeof *a);
  a->sin_family = AF_INET; a->sin_addr.s_addr = htonl(INADDR_LOOPBACK); a->sin_port = 0;
  if (l == INVALID_SOCKET || bind(l, (struct sockaddr *)a, sizeof *a) != 0 || listen(l, 200) != 0 || getsockname(l, (struct sockaddr *)a, &n) != 0) abort();
  return l;
}


/* a connection that nobody will accept */
static SOCKET dial(void) {
  struct sockaddr_in a;
  SOCKET s = socket(AF_INET, SOCK_STREAM, 0);
  closesocket(listener(&a));
  nonblock(s);
  if (connect(s, (struct sockaddr *)&a, sizeof a) == 0) abort();
  return s;
}
/* it was refused, within ms (Windows tries for 2 s, Linux and Wine know it at once); takes nothing from the loop */
static int is_refused(SOCKET s, int ms) {
#ifdef _WIN32
  fd_set x;
  struct timeval t;
  t.tv_sec = ms / 1000; t.tv_usec = ms % 1000 * 1000;
  FD_ZERO(&x); FD_SET(s, &x);
  return select(0, NULL, NULL, &x, &t) == 1;
#else
  struct pollfd p;
  p.fd = s; p.events = POLLOUT; p.revents = 0;
  return poll(&p, 1, ms) == 1;
#endif
}

static SOCKET s0;
static int mode, w_s, w_s2, w_x, rounds, told;
static sig x;
static fmn_ffi_pending pend;

static void s_cb(fd_t fd, int revents, void *env) {
  (void)fd; (void)env;
  if (!(revents & POLLERR)) { fmn_ffi_fail_int(pend, revents); return; }
  told++;
  if (mode == 3 && told < 2) { fmn_ffi_unwatch(env == NULL ? w_s : w_s2); return; }
  fmn_ffi_unwatch(w_s);
  if (mode == 3) fmn_ffi_unwatch(w_s2);
  if (mode == 4) { fmn_ffi_fail_int(pend, -4); return; }
  closesocket(s0);
  fmn_ffi_succeed_int(pend, told);
}
static void fresh_cb(fd_t fd, int revents, void *env) {
  (void)fd; (void)env;
  fmn_ffi_unwatch(w_s);
  closesocket(s0);
  fmn_ffi_succeed_int(pend, (revents & (POLLERR | POLLHUP)) ? -5 : 0);
}
/* the signal's watch is the older one, so its callback runs first in a round that finds both */
static void x_cb(fd_t fd, int revents, void *env) {
  (void)fd; (void)revents; (void)env;
  if (rounds++ == 0 && !is_refused(s0, 0)) {          /* the signal stays: the next round finds it and the socket */
    if (!is_refused(s0, 20000)) abort();
    return;
  }
  fmn_ffi_unwatch(w_x);
  sig_close(x);
  fmn_ffi_unwatch(w_s);
  if (mode == 2) { w_s = WATCH_SOCK(s0, POLLOUT | POLLIN, s_cb, NULL); return; }
  closesocket(s0);                                    /* 4: never told; its number is free */
  {
    struct sockaddr_in a;
    SOCKET l = listener(&a), n = socket(AF_INET, SOCK_STREAM, 0);
    nonblock(n);
    if (connect(n, (struct sockaddr *)&a, sizeof a) != 0 && !BLOCKED() && errno != EINPROGRESS) abort();
    s0 = n;
    w_s = WATCH_SOCK(s0, POLLOUT, fresh_cb, NULL);
    (void)l;                                          /* stays open: its connection is in the backlog */
  }
}
int r_refused(int64_t m, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  (void)ok; (void)err;
  net_init();
  mode = (int)m; rounds = told = 0; pend = pt;
  s0 = dial();
  if (mode == 0 && !is_refused(s0, 20000)) abort();
  if (mode == 2 || mode == 4) { x = sig_new(); sig_fire(x); w_x = WATCH_SIG(x, x_cb, NULL); }
  w_s = WATCH_SOCK(s0, POLLOUT, s_cb, NULL);
  if (mode == 3) w_s2 = WATCH_SOCK(s0, POLLIN, s_cb, (void *)1);
  return FMN_FFI_PENDING;
}
