/* host.c -- STACK-MSG: a GUI host (runtime/fic_host.h) of one start and stop, linked as a stand-in libficgui.a. SM_THREAD=1: the host makes every
 * call on a thread of its own, else on its first thread. SM_AFTER=1: after fic_rx_stop the host's thread runs out of stack itself. */
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <process.h>
#include <windows.h>
#else
#include <pthread.h>
#include <sys/stat.h>
#endif
#include "fic_host.h"

static void h_patch(void *h, const uint8_t *p, size_t n) { (void)h; (void)p; (void)n; }
static void h_step(void *h, int bits) { (void)h; (void)bits; }
static void h_text(void *h, const char *p, size_t n) { (void)h; (void)p; (void)n; }
static void h_listen(void *h, int t, const char *p, size_t n, int32_t k) { (void)h; (void)t; (void)p; (void)n; (void)k; }
static void h_tok(void *h, int32_t k) { (void)h; (void)k; }
static void h_more(void *h, int32_t k, const char *p, size_t n) { (void)h; (void)k; (void)p; (void)n; }
static void h_call(void *h, const char *p, size_t n, int32_t k) { (void)h; (void)p; (void)n; (void)k; }
#ifdef _WIN32
static void h_watch(void *h, intptr_t fd, int kind, int events, int32_t id) { (void)h; (void)fd; (void)kind; (void)events; (void)id; }
static void h_unwatch(void *h, intptr_t fd, int kind, int32_t id) { (void)h; (void)fd; (void)kind; (void)id; }
#else
static void h_watch(void *h, int fd, int events, int32_t id) { (void)h; (void)fd; (void)events; (void)id; }
static void h_unwatch(void *h, int32_t id) { (void)h; (void)id; }
#endif
static int deep(int n) { volatile char b[64]; b[n & 63] = 1; return n < 0 ? 0 : (deep(n + 1) * 3 + b[n & 63]) % 1000003; }

static void work(void) {
  static fic_rx_hooks k;
  k.dom_patch = h_patch; k.dom_step = h_step; k.dom_title = h_text; k.dom_listen = h_listen; k.dom_unlisten = h_tok; k.dom_more = h_more;
  k.dom_end = h_tok; k.dom_raf = h_tok; k.dom_raf_cancel = h_tok; k.dom_call = h_call;
  k.host_cancel = h_tok; k.watch = h_watch; k.unwatch = h_unwatch;
  printf("start %g\n", fic_rx_start(&k, NULL, 0, 0, NULL, 0));
  printf("stop %d\n", fic_rx_stop());
  fflush(stdout);
  if (getenv("SM_AFTER") != NULL) printf("%d\n", deep(1));
}
#ifdef _WIN32
static unsigned __stdcall entry(void *a) { (void)a; work(); return 0; }
#else
static void *entry(void *a) { (void)a; work(); return NULL; }
#endif

int main(int argc, char **argv) {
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
  if (getenv("SM_THREAD") == NULL) { work(); return 0; }
#ifdef _WIN32
  { HANDLE t = (HANDLE)_beginthreadex(NULL, 0, entry, NULL, 0, NULL); WaitForSingleObject(t, INFINITE); }
#else
  { pthread_t t; if (pthread_create(&t, NULL, entry, NULL) != 0) return 75; pthread_join(t, NULL); }
#endif
  return 0;
}
