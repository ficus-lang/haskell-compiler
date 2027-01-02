/* probe.c -- STACK-MSG: faults that a Firmiana program cannot be made to have, against runtime/fmn_stack.h (firmiana-tests/stackmsg/run.py). */
#include "fmn_win.h"
#include "fmn_win_out.h"
#include "fmn_stack.h"
#include "fmn_rt.h"
#include "fmn_pool.h"
#include <signal.h>
#include <unistd.h>
#ifndef _WIN32
#include <sys/mman.h>
#endif

static const char *mode;
static int is(const char *s) { return strcmp(mode, s) == 0; }
static volatile int64_t sink;
static int64_t deep(int64_t n) { volatile char b[64]; b[n & 63] = 1; return n < 0 ? 0 : (deep(n + 1) * 3 + b[n & 63]) % 1000003; }
static int64_t wide(int64_t n) { volatile char b[40000]; b[0] = 1; b[(n * 7) % 40000] = 2; return n < 0 ? 0 : (wide(n + 1) * 3 + b[0]) % 1000003; }       /* frames of ten pages */
#ifndef _WIN32
static char *low;                                          /* the end of the program thread's stack */
/* a fault at the end of the stack's address range while the stack is nearly empty: not a stack that ran out */
static void wild(void) { *(volatile char *)(low - 100) = 1; }
static void *plain(void *f) { (void)f; sink = is("shim-null") ? *(volatile int *)16 : deep(1); return NULL; }
static void other(int sig) { static const char t[] = "the host's own handler\n"; (void)sig; if (write(2, t, sizeof t - 1) < 0) _exit(9); _exit(7); }
#endif

static int body(void) {
  fputs("start\n", stdout); fflush(stdout);
  if (is("deep")) sink = deep(1);
  else if (is("wide")) sink = wide(1);
  else if (is("null")) sink = *(volatile int *)16;
  else if (is("abort")) abort();
#ifndef _WIN32
  else if (is("wild")) { pthread_attr_t a; void *p; size_t n; pthread_getattr_np(pthread_self(), &a); pthread_attr_getstack(&a, &p, &n); low = (char *)p; wild(); }
  else if (is("kill")) kill(getpid(), SIGSEGV);
  else if (is("shim-null") || is("shim-deep")) { pthread_t t; pthread_create(&t, NULL, plain, NULL); pthread_join(t, NULL); }
  /* a write to a page that is read-only wherever it is: tcc 0.9.27 puts a `static const char[]` into .data, which is writable */
  else if (is("prot")) { void *ro = mmap(NULL, 4096, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0); if (ro != MAP_FAILED) *(volatile char *)ro = 1; }
#endif
  return 0;
}

int main(int argc, char **argv) {
  mode = argc > 1 ? argv[1] : "none";
#ifndef _WIN32
  if (argc > 2 && strcmp(argv[2], "handler") == 0) signal(SIGSEGV, other);
#endif
  return fmn_run_main(body);
}
