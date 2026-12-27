/* AL-3: the looks at the class lists (fmn_free_turn, fmn_pool_look; fmn_pool.h, and fmn_mt_look.h with -DFMN_MT): cells freed by small walks in a
 * scattered order go into the page bitmaps and come back in address order; when a list is left alone; the look while the walks are plain; no
 * cell lost or given out twice; with -DFMN_MT the cells of another thread's slabs. Each line of the output is one check. Also built by TinyC. */
#define _POSIX_C_SOURCE 200809L
#undef FMN_NO_POOL
#undef FMN_NO_BITMAP_POOL           /* this test needs the pool */
#define FMN_COUNT_OBJECTS 1
#define FMN_BULK_STATS 1
static unsigned min_slabs = 1;
#define FMN_LOOK_WALKS 500
#define FMN_LOOK_SLABS min_slabs
#define FMN_LOOK_CELLS 2000
#include "fmn_rt.h"
#include "fmn_pool.h"
#ifdef FMN_MT
#  include <pthread.h>
#endif
#define W FMN_LOOK_WALKS
#define N 20011                     /* a prime, so every step below gives a permutation */

static int bad;
#define CHECK(what, c) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } } while (0)

static fmn_ref cells[N];
static void make(unsigned c, size_t n, uint64_t v) { size_t i; for (i = 0; i < n; i++) { cells[i] = (fmn_ref)fmn_alloc(c * 8u, 1, 0); ((uint64_t *)(void *)cells[i])[1] = v + i; } }
/* each a walk of one object, in the order 0, step, 2 step .. modulo n; 0: a cell was not as it was made */
static int drop(size_t n, size_t step, uint64_t v) {
  size_t i, k = 0; int ok = 1;
  for (i = 0; i < n; i++) { ok &= ((uint64_t *)(void *)cells[k])[1] == v + k; fmn_drop(cells[k]); k += step; if (k >= n) k -= n; }
  return ok;
}
static size_t length(unsigned c) { size_t n = 0; void *p; for (p = fmn_free_list[c]; p != NULL; p = *(void **)p) n++; return n; }
/* of the cells in the order they were made, those not next to the one before */
static size_t far(unsigned c, size_t n) { size_t i, k = 0; for (i = 1; i < n; i++) k += (uintptr_t)cells[i] - (uintptr_t)cells[i - 1] != c * 8u; return k; }
static void start(void) { fmn_walk_hist = 0; fmn_walk_run = FMN_WALK_RUN - 1; fmn_walk_left = W; fmn_walk_rounds = 0; fmn_n_swept = fmn_n_look = fmn_n_bulk = 0; }

static void looks(void) {
  size_t s, m, r, i;
  int ok;
  start(); make(3, N, 7); drop(N, 7919, 7);
  CHECK("small walks out of order: the list goes into the bitmaps", fmn_n_look == N / W && fmn_n_swept > 0 && fmn_n_bulk > N - FMN_LOOK_CELLS - 2 * W && length(3) < FMN_LOOK_CELLS + W);
  m = length(3); make(3, N, 7); CHECK("and comes back in address order", far(3, N) < m + N / 20);
  start(); for (i = 0; i < N; i++) fmn_drop(cells[i]);
  CHECK("a list in address order stays", fmn_n_look == N / W && fmn_n_swept == 0 && fmn_n_bulk == 0 && length(3) >= N);

  make(5, 1900, 1); start(); drop(1900, 911, 1); for (i = 0; i < W; i++) fmn_drop((fmn_ref)fmn_alloc(48, 1, 0));
  CHECK("a list shorter than FMN_LOOK_CELLS stays", fmn_n_look > 0 && fmn_n_swept == 0 && length(5) >= 1900);

  make(7, N, 1); start(); min_slabs = (unsigned)fmn_slab_count + 1; drop(N, 7919, 1);
  CHECK("a pool of fewer than FMN_LOOK_SLABS slabs: no look", fmn_n_look == 0 && fmn_n_bulk == 0 && length(7) >= N);
  min_slabs = 1; make(7, N, 1);

  start(); fmn_walk_hist = FMN_WALK_PLAIN; fmn_walk_left = 1; drop(N, 7919, 1);
  CHECK("the walks are plain and small: a look too, and it ends them", fmn_n_look > 0 && fmn_n_swept > 0 && fmn_walk_hist == 0 && fmn_walk_run == 0);
  make(8, N, 1); start(); fmn_walk_hist = FMN_WALK_PLAIN; fmn_walk_left = 1; for (i = 0; i < N; i++) fmn_drop(cells[i]);
  CHECK("plain and in order: they stay plain", fmn_n_look > 0 && fmn_n_swept == 0 && fmn_walk_hist != 0);

  start(); make(3, N, 0); drop(N, 7919, 0); s = fmn_slab_count;
  for (r = 1, ok = 1, m = 0; r < 40; r++) {
    size_t n = N - 1000 * (r % 5);
    make(3, n, r); m += far(3, n); ok &= drop(n, 7919 % n, r);
  }
  CHECK("40 rounds: contents hold, no growth, the order holds", ok && fmn_slab_count == s && m < 40 * (size_t)N / 4);
}

#ifdef FMN_MT
static fmn_ref theirs[N];
static void *leave(void *arg) { size_t i; (void)arg; for (i = 0; i < N; i++) theirs[i] = (fmn_ref)fmn_alloc(80, 1, 0); fmn_mt_thread_end(); return NULL; }
/* cells of an ended thread's slabs, which this thread frees: never marked, none lost, and few of them walked at a look */
static void foreign(void) {
  pthread_t t;
  size_t i, k, n, mine = 0;
  void *p;
  if (pthread_create(&t, NULL, leave, NULL) != 0) abort();
  pthread_join(t, NULL);
  start(); make(10, N, 1);
  n = length(10);
  for (i = 0, k = 0; i < N; i++) { fmn_drop(theirs[k]); fmn_drop(cells[k]); k = (k + 7919) % N; }
  for (p = fmn_free_list[10], i = 0; p != NULL; p = *(void **)p) { if (FMN_SLAB_OF(p)->owner == fmn_heap_self) mine++; else i++; }
  if (!(i == N && fmn_n_swept > 0 && fmn_n_bulk > 0 && fmn_n_bulk + mine == N + n)) bad = 1;
}
#endif

int main(void) {
  looks();
#ifdef FMN_MT
  foreign();
  fmn_mt_stats_collect();
#endif
  CHECK("nothing live", !bad && fmn_live_objects == 0);
#ifdef FMN_MT
  fmn_mt_stacks_free(); fmn_mt_pool_release_all();
#else
  fmn_pool_release();
#endif
  return bad;
}
