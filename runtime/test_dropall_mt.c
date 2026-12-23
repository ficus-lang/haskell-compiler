/* test_dropall_mt.c -- DROPALL-MT: FIC_DROP_ALL's registry of the live objects with several threads (runtime/fic_mt_dropall.h: its lock).
 * Every round four threads drop the list that a neighbour made in the round before (a crossing: registered on one thread, freed on
 * another), build a new one and grow a vector (fic_vector_regrow: the block leaves the registry and enters it again). Without the lock an
 * entry is lost and a drop stops as "free of an object that is not live". The strings of the last round stay for fic_shutdown, made by
 * threads that ended: it must find each of them, sound, and free them. Built with -DFIC_MT -DFIC_RC -DFIC_DROP_ALL, also under
 * ThreadSanitizer (no report allowed); output in test_dropall_mt.expected (with fic_shutdown's line). */
#include "fic_rt.h"
#include "fic_vector.h"
#include "fic_mt_cross.h"
#include <pthread.h>

#define THREADS 4
#define ROUNDS 12
#define CELLS 3000
#define KEPT 25

typedef struct { int id, last; fic_ref in, out; int64_t sum; } job;

static fic_ref mkstr(int64_t k) {
  char b[40]; size_t n; fic_string *r;
  sprintf(b, "string %lld", (long long)k); n = strlen(b);
  r = (fic_string *)fic_alloc(sizeof(fic_string) + n + 1, FIC_TAG_STRING, 0);
  r->len = r->units = (int64_t)n; r->data = r->bytes; memcpy(r->bytes, b, n + 1);
  return &r->h;
}
static fic_ref mklist(int64_t n) {
  fic_ref xs = fic_dup(&fic_nul0);
  int64_t i;
  for (i = 0; i < n; i++) {
    fic_ref c = (fic_ref)fic_alloc(8 + 16, 1, 2);
    ((fic_ref *)(c + 1))[0] = mkstr(i); ((fic_ref *)(c + 1))[1] = xs; xs = c;
  }
  return xs;
}
static void *work(void *arg) {
  job *j = (job *)arg;
  int64_t i;
  fic_ref v = fic_vector_new(0, sizeof(int64_t), NULL);
  if (j->in != NULL) fic_drop(j->in);
  for (i = 0; i < CELLS; i++) v = fic_vector_push(&i, v, "test");
  for (i = 0; i < FIC_VECTOR(v)->len; i++) j->sum += ((int64_t *)(void *)FIC_VECTOR(v)->data)[i];
  fic_drop(v);
  if (j->last) { for (i = 0; i < KEPT; i++) (void)mkstr(j->id * 100 + i); j->out = NULL; }      /* left alive on purpose */
  else { j->out = mklist(CELLS); fic_cross(j->out); }
  fic_mt_thread_end();
  return NULL;
}

int main(void) {
  pthread_t t[THREADS];
  job j[THREADS];
  fic_ref made[THREADS];
  int r, i, ok = 1;
  for (i = 0; i < THREADS; i++) made[i] = NULL;
  for (r = 0; r < ROUNDS; r++) {
    for (i = 0; i < THREADS; i++) { j[i].id = i; j[i].last = r == ROUNDS - 1; j[i].in = made[(i + 1) % THREADS]; j[i].out = NULL; j[i].sum = 0; }
    for (i = 0; i < THREADS; i++) if (pthread_create(&t[i], NULL, work, &j[i]) != 0) abort();
    for (i = 0; i < THREADS; i++) pthread_join(t[i], NULL);
    for (i = 0; i < THREADS; i++) { made[i] = j[i].out; if (j[i].sum != (int64_t)CELLS * (CELLS - 1) / 2) ok = 0; }
  }
  printf("%s lists freed by another thread, vectors grown\n", ok ? "ok  " : "FAIL");
  fflush(stdout);
  return fic_shutdown() != 0 || !ok;
}
