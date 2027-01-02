/* LD_PRELOAD: the touched bytes of the program thread's stack, printed on stderr when it ends or the program exits */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include "probe_map.h"
static int done;
static void report(void) {
  pthread_attr_t a; void *lo; size_t n; static unsigned char v[1 << 19];
  if (done || pthread_getattr_np(pthread_self(), &a)) return;
  pthread_attr_getstack(&a, &lo, &n); if (n < (64u << 20)) return;     /* the big stack only */
  done = 1; size_t pages = n / 4096, t = 0;
  for (size_t at = 0; at < pages; at += sizeof v) {
    size_t k = pages - at < sizeof v ? pages - at : sizeof v;
    if (mincore((char *)lo + at * 4096, k * 4096, v) == 0) for (size_t i = 0; i < k; i++) t += v[i] & 1;
  }
  fprintf(stderr, "STACK_KB %zu\n", t * 4);
  if (getenv("PROBE_MAP")) probe_map(lo, pages);
}
struct st { void *(*f)(void *); void *x; };
static void *go(void *p) { struct st s = *(struct st *)p; free(p); void *r = s.f(s.x); report(); return r; }
int pthread_create(pthread_t *t, const pthread_attr_t *a, void *(*f)(void *), void *x) {
  int (*real)(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *) = dlsym(RTLD_NEXT, "pthread_create");
  struct st *s = malloc(sizeof *s); s->f = f; s->x = x; return real(t, a, go, s);
}
__attribute__((destructor)) static void fini(void) { report(); }
