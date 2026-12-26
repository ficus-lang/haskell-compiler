/* rxhost.c -- WIN-B: a small GUI host (runtime/fmn_host.h) for the test win-reactor (loopcases.py), linked as a stand-in libfmngui.a on
 * Windows and on Linux. Its loop waits for the watches of the program and for the delay the program returned, on the real clock. It
 * prints every value of an outgoing port, runs the program until it sends "end", stops it, and does the same once more (a restart).
 * It checks: the wake (watch 0) is watched first; a watch never names a handle that is still watched under another id (the order of
 * unwatch and watch in one call); unwatch names the handle and the kind of its watch; a timer is never early.
 * Linux: `APP pack PAGE -o OUT --id ID` copies the program (firmiana-tests/hostrx/ffi_cases.py). */
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <winsock2.h>
#include <windows.h>
typedef intptr_t fd_t;
#else
#include <poll.h>
#include <sys/stat.h>
#include <time.h>
typedef int fd_t;
#endif
#include "fmn_host.h"

#define MAXW 64
typedef struct { int32_t id; fd_t fd; int kind, events; } W;
static W ws[MAXW];
static int nw, ended, in_call;

#ifdef _WIN32
static double now_ms(void) { LARGE_INTEGER c, f; QueryPerformanceCounter(&c); QueryPerformanceFrequency(&f); return (double)c.QuadPart * 1000.0 / (double)f.QuadPart; }
#else
static double now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double)t.tv_sec * 1000 + (double)t.tv_nsec / 1e6; }
#endif
static void bad(const char *what) { printf("WRONG: %s\n", what); }

static void add(fd_t fd, int kind, int events, int32_t id) {
  int i;
  if (!in_call) bad("a hook outside a call");
  if (nw == 0 && id != 0) bad("the first watch is not the wake");
  for (i = 0; i < nw; i++) if (ws[i].id == id || (ws[i].fd == fd && ws[i].events == events)) bad("a watch of a handle that is watched already");
  if (nw == MAXW) { bad("too many watches for this host"); return; }
  ws[nw].id = id; ws[nw].fd = fd; ws[nw].kind = kind; ws[nw++].events = events;
}
static int drop(int32_t id) {
  int i;
  for (i = 0; i < nw && ws[i].id != id; i++) {}
  if (i == nw) bad("unwatch of an id that is not watched");
  return i;
}
static void gone(int i) { if (i < nw) { memmove(ws + i, ws + i + 1, (size_t)(nw - i - 1) * sizeof *ws); nw--; } }
#ifdef _WIN32
static void h_watch(void *h, intptr_t fd, int kind, int events, int32_t id) { (void)h; add(fd, kind, events, id); }
static void h_unwatch(void *h, intptr_t fd, int kind, int32_t id) {
  int i = drop(id);
  (void)h;
  if (i < nw && (ws[i].fd != fd || ws[i].kind != kind)) bad("unwatch names another handle or kind");
  if (i < nw && kind == FMN_WATCH_SOCKET) WSAEventSelect((SOCKET)fd, NULL, 0);
  gone(i);
}
#else
static void h_watch(void *h, int fd, int events, int32_t id) { (void)h; add(fd, 0, events, id); }
static void h_unwatch(void *h, int32_t id) { (void)h; gone(drop(id)); }
#endif

static void h_patch(void *h, const uint8_t *p, size_t n) { (void)h; (void)p; (void)n; }
static void h_step(void *h, int bits) { (void)h; (void)bits; }
static void h_text(void *h, const char *p, size_t n) { (void)h; (void)p; (void)n; }
static void h_listen(void *h, int t, const char *p, size_t n, int32_t k) { (void)h; (void)t; (void)p; (void)n; (void)k; }
static void h_tok(void *h, int32_t k) { (void)h; (void)k; }
static void h_more(void *h, int32_t k, const char *p, size_t n) { (void)h; (void)k; (void)p; (void)n; }
static void h_call(void *h, const char *p, size_t n, int32_t k) { (void)h; (void)p; (void)n; (void)k; }
static void h_nav(void *h, int op, const char *u, size_t n) { (void)h; (void)op; (void)u; (void)n; }
static void h_start(void *h, const char *a, size_t an, const char *b, size_t bn, int32_t k) { (void)h; (void)a; (void)an; (void)b; (void)bn; (void)k; }
static void h_port(void *h, int port, const char *j, size_t n, const fmn_rx_vec *att, size_t natt) {
  (void)h; (void)port; (void)att; (void)natt;
  printf("%.*s\n", (int)n, j);
  if (n == 5 && memcmp(j, "\"end\"", 5) == 0) ended = 1;
}

/* waits at most ms (< 0: no limit): the index of a ready watch and its revents, or -1 */
static int wait_one(double ms, int *revents) {
  int i;
#ifdef _WIN32
  static int idle;
  int out = 0;
  HANDLE hs[MAXW], se = NULL;
  DWORD n = 0, t = ms < 0 ? 10000 : (DWORD)ms + 1, r;
  for (i = 0; i < nw; i++) {
    if (ws[i].kind == FMN_WATCH_HANDLE) { if (WaitForSingleObject((HANDLE)ws[i].fd, 0) == WAIT_OBJECT_0) { *revents = POLLIN; return i; } hs[n++] = (HANDLE)ws[i].fd; }
    else {
      WSAPOLLFD p;
      p.fd = (SOCKET)ws[i].fd; p.events = (short)ws[i].events; p.revents = 0;
      if (se == NULL) hs[n++] = se = CreateEventA(NULL, TRUE, FALSE, NULL);
      WSAEventSelect((SOCKET)ws[i].fd, se, FD_READ | FD_WRITE | FD_ACCEPT | FD_CONNECT | FD_CLOSE);
      if (WSAPoll(&p, 1, 0) > 0) { *revents = p.revents; CloseHandle(se); idle = 0; return i; }
      if (ws[i].events & POLLOUT) out = 1;
    }
  }
  if (out && t > 20) t = 20;                            /* no FD_WRITE comes without a send that failed (runtime/fmn_win_wait.h): ask again */
  r = WaitForMultipleObjects(n, hs, FALSE, t);
  if (se != NULL) CloseHandle(se);
  idle = r == WAIT_TIMEOUT && ms < 0 ? idle + (int)t : 0;
  if (idle >= 10000) return -2;
  return -1;                                            /* the next round finds it */
#else
  struct pollfd p[MAXW];
  int r;
  for (i = 0; i < nw; i++) { p[i].fd = ws[i].fd; p[i].events = (short)ws[i].events; p[i].revents = 0; }
  r = poll(p, (nfds_t)nw, ms < 0 ? 10000 : (int)ms + 1);
  if (r == 0 && ms < 0) return -2;
  for (i = 0; i < nw; i++) if (p[i].revents != 0) { *revents = p[i].revents; return i; }
  return -1;
#endif
}

static int once(const fmn_rx_hooks *k) {
  double r, at, due = -1;
  int code;
  ended = 0;
  in_call = 1; r = fmn_rx_start(k, NULL, 0, 0, NULL, 0); in_call = 0;
  for (;;) {
    int i, re = 0;
    at = now_ms();
    if (r == -2) { printf("failed: %s\n", fmn_rx_error()); break; }
    if (ended) break;
    due = r >= 0 ? at + r : -1;
    if (r == -3) { in_call = 1; r = fmn_rx_continue(); in_call = 0; continue; }
    i = r >= 0 && r <= 0 ? -1 : wait_one(r, &re);
    if (i == -2) { printf("WRONG: nothing for 10 seconds\n"); break; }
    in_call = 1;
    if (i >= 0) r = fmn_rx_ready(ws[i].id, re);
    else if (due >= 0 && now_ms() >= due) r = fmn_rx_tick();
    else r = due >= 0 ? (due - now_ms() > 0 ? due - now_ms() : 0) : -1;
    in_call = 0;
  }
  in_call = 1; code = fmn_rx_stop(); in_call = 0;
  printf("stopped %d, watches left %d\n", code, nw);
  return code;
}

int main(int argc, char **argv) {
  static fmn_rx_hooks k;
#ifndef _WIN32
  if (argc == 7 && strcmp(argv[1], "pack") == 0) {
    static char b[65536];
    FILE *in = fopen("/proc/self/exe", "rb"), *out = fopen(argv[4], "wb");
    size_t n;
    if (in == NULL || out == NULL) return 74;
    while ((n = fread(b, 1, sizeof b, in)) > 0) fwrite(b, 1, n, out);
    fclose(in);
    return fclose(out) == 0 && chmod(argv[4], 0755) == 0 ? 0 : 74;
  }
#endif
  (void)argc; (void)argv;
  k.dom_patch = h_patch; k.dom_step = h_step; k.dom_title = h_text; k.dom_listen = h_listen; k.dom_unlisten = h_tok; k.dom_more = h_more;
  k.dom_end = h_tok; k.dom_raf = h_tok; k.dom_raf_cancel = h_tok; k.dom_call = h_call; k.nav = h_nav; k.port_out = h_port;
  k.host_start = h_start; k.host_cancel = h_tok; k.watch = h_watch; k.unwatch = h_unwatch;
  once(&k);
  once(&k);
  fflush(stdout);
  return 0;
}
