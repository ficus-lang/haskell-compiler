#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include "fic_ffi.h"

typedef struct { int64_t limit; fic_ffi_pending pt; } Job;

static void *work(void *arg) {
  Job *job = arg;
  int64_t found = 0;
  for (int64_t n = 2; n < job->limit; n++) {
    int64_t d = 2;
    while (d * d <= n && n % d != 0) d++;
    found += d * d > n;
  }
  fic_ffi_succeed_int(job->pt, found);   /* allowed from any thread */
  free(job);
  return NULL;
}

static int failed(fic_str *err, const char *why) {
  *err = fic_ffi_string(why, strlen(why));
  return 1;
}

int demo_count(int64_t limit, int64_t *ok, fic_str *err, fic_ffi_pending pt) {
  pthread_t thread;
  Job *job;
  (void)ok;   /* the result comes from the thread */
  if (limit < 0) return failed(err, "negative limit");
  job = malloc(sizeof *job);
  if (job == NULL) return failed(err, "no memory");
  job->limit = limit;   /* copy the arguments: they are gone after return */
  job->pt = pt;
  if (pthread_create(&thread, NULL, work, job) != 0) { free(job); return failed(err, "no thread"); }
  pthread_detach(thread);
  return FIC_FFI_PENDING;
}
