/* GUI-R4e (firmiana-tests/hostrx/ffi_cases.py): the C side of RxAsync and RxPost, a native .gui's shims.
 *   rxa_slow (extern task async): a thread completes the token with 42 after ms milliseconds of real time.
 *   rxp_start (extern task, synchronous): a pipe watched with fmn_ffi_watch, and a thread that posts once (fmn_post), waits until the
 *     posted function has run on the program's thread, then writes n lines "1" .. "n" and closes the pipe. The watch's callback
 *     sends each whole line to the port `lines` and unwatches at the end of the pipe. The order is fixed: posted, then the lines. */
#define _POSIX_C_SOURCE 200809L
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "fmn_ffi.h"
#include "fmn_ports_api.h"

/* one C file for both programs: the completion functions exist only in a program with an asynchronous extern task (RxAsync) */
#if defined(__GNUC__)
#pragma weak fmn_ffi_succeed_int
#endif

static void sleep_ms(long ms) { struct timespec t = { ms / 1000, (ms % 1000) * 1000000L }; nanosleep(&t, NULL); }

/* ---- rxa_slow ---- */
struct slow { fmn_ffi_pending pt; long ms; };
static void *slow_run(void *a) {
  struct slow s = *(struct slow *)a;
  free(a);
  sleep_ms(s.ms);
  fmn_ffi_succeed_int(s.pt, 42);
  return NULL;
}
/* extern task async "rxa_slow" slow : Int -> Task Never Int */
int rxa_slow(int64_t ms, int64_t *ok, fmn_ffi_pending pt) {
  pthread_t t;
  struct slow *s = malloc(sizeof *s);
  (void)ok;
  if (s == NULL) fmn_ffi_crash("rxa_slow: no memory");
  s->pt = pt; s->ms = (long)ms;
  if (pthread_create(&t, NULL, slow_run, s) != 0) fmn_ffi_crash("rxa_slow: no thread");
  pthread_detach(t);
  return FMN_FFI_PENDING;
}

/* ---- rxp_start ---- */
static int pfd[2] = { -1, -1 }, wid;
static long nlines;
static char buf[256];
static size_t nbuf;
static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t cv = PTHREAD_COND_INITIALIZER;
static int posted_ran;

static void posted(void *env) {                     /* the program's thread */
  (void)env;
  fmn_port_send_json("lines", "\"posted\"", 8);
  pthread_mutex_lock(&mu); posted_ran = 1; pthread_cond_signal(&cv); pthread_mutex_unlock(&mu);
}
static void *writer(void *a) {
  long i;
  char line[32];
  (void)a;
  if (fmn_post(posted, NULL) != 0) abort();
  pthread_mutex_lock(&mu);
  while (!posted_ran) pthread_cond_wait(&cv, &mu);
  pthread_mutex_unlock(&mu);
  for (i = 1; i <= nlines; i++) {
    int n = snprintf(line, sizeof line, "%ld\n", i);
    if (write(pfd[1], line, (size_t)n) != n) abort();
    sleep_ms(5);
  }
  close(pfd[1]);
  return NULL;
}
static void on_read(int fd, int revents, void *env) {   /* the program's thread */
  ssize_t k;
  char *nl;
  (void)revents; (void)env;
  k = read(fd, buf + nbuf, sizeof buf - 1 - nbuf);
  if (k <= 0) { fmn_ffi_unwatch(wid); close(fd); return; }
  nbuf += (size_t)k;
  while ((nl = memchr(buf, '\n', nbuf)) != NULL) {
    char json[64];
    int n = snprintf(json, sizeof json, "\"%.*s\"", (int)(nl - buf), buf);
    fmn_port_send_json("lines", json, (size_t)n);
    nbuf -= (size_t)(nl + 1 - buf);
    memmove(buf, nl + 1, nbuf);
  }
}
/* extern task "rxp_start" start : Int -> Task Never () */
int rxp_start(int64_t n) {
  pthread_t t;
  nlines = (long)n;
  if (pipe(pfd) != 0) fmn_ffi_crash("rxp_start: no pipe");
  wid = fmn_ffi_watch(pfd[0], POLLIN, on_read, NULL);
  if (wid <= 0) fmn_ffi_crash("rxp_start: no watch");
  if (pthread_create(&t, NULL, writer, NULL) != 0) fmn_ffi_crash("rxp_start: no thread");
  pthread_detach(t);
  return 0;
}
