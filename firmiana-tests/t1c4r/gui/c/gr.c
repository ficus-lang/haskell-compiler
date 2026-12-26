/* T1c-4 review (firmiana-tests/t1c4r/gui.py): the C of GrApp and GrIo, a native .gui's shims.
 *   gr_add, gr_name (extern task, synchronous): not thread safe (plain statics); gr_off says how many calls ran on another thread than
 *     gr_here's.
 *   gr_thread: a thread of the user's own that posts (fmn_post) every millisecond for ms milliseconds: it lives on over fmn_rx_stop.
 *   gr_slow (extern task async): a thread completes the token with v after ms milliseconds, whatever happened to the program meanwhile
 *     (it has no cancel function: "a first completion after a cancel is legal and ignored", runtime/fmn_ffi_async.h). */
#define _POSIX_C_SOURCE 200809L
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "fmn_ffi.h"

#if defined(__GNUC__)
#pragma weak fmn_ffi_succeed_int
#endif

static void sleep_ms(long ms) { struct timespec t = { ms / 1000, (ms % 1000) * 1000000L }; nanosleep(&t, NULL); }

static pthread_t home;
static int64_t sum, off;
static char last[64];
int gr_here(int64_t *ok) { home = pthread_self(); *ok = 0; return 0; }
int gr_add(int64_t x, int64_t *ok) { sum += x; if (!pthread_equal(home, pthread_self())) off++; *ok = x; return 0; }
int gr_name(const char *p, size_t n, fmn_str *ok, fmn_str *err) {
  if (!pthread_equal(home, pthread_self())) off++;
  if (n > 40) n = 40;
  memcpy(last, p, n); last[n] = 0;
  if (n % 5 == 0) { *err = fmn_ffi_string("no", 2); return 1; }
  strcat(last, "!"); *ok = fmn_ffi_string(last, strlen(last));
  return 0;
}
int gr_off(int64_t *ok) { *ok = off; return 0; }

static int64_t posted_n;                            /* the program's thread only */
static void posted(void *env) { (void)env; posted_n++; }
static void *poster(void *a) {
  long ms = (long)(intptr_t)a, i;
  for (i = 0; i < ms; i++) { if (fmn_post(posted, NULL) != 0) abort(); sleep_ms(1); }
  return NULL;
}
int gr_thread(int64_t ms, int64_t *ok) {
  pthread_t t;
  if (pthread_create(&t, NULL, poster, (void *)(intptr_t)ms) != 0) fmn_ffi_crash("gr_thread: no thread");
  pthread_detach(t);
  *ok = posted_n;
  return 0;
}

struct slow { fmn_ffi_pending pt; long ms; int64_t v; };
static void *slow_run(void *a) {
  struct slow s = *(struct slow *)a;
  free(a);
  sleep_ms(s.ms);
  fmn_ffi_succeed_int(s.pt, s.v);
  return NULL;
}
int gr_slow(int64_t ms, int64_t v, int64_t *ok, fmn_ffi_pending pt) {
  pthread_t t;
  struct slow *s = malloc(sizeof *s);
  (void)ok;
  if (s == NULL) fmn_ffi_crash("gr_slow: no memory");
  s->pt = pt; s->ms = (long)ms; s->v = v;
  if (pthread_create(&t, NULL, slow_run, s) != 0) fmn_ffi_crash("gr_slow: no thread");
  pthread_detach(t);
  return FMN_FFI_PENDING;
}
