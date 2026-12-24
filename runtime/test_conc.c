/* test_conc.c -- T1c-1: the MT runtime under real threads (raw pthreads; no scheduler yet). Run under ThreadSanitizer (must report
 * nothing) and AddressSanitizer by runtime/test.sh; output in test_conc.expected.
 *
 * Threads pass messages through a channel (a mutex and a condition variable, the happens-before of a send); a message crosses with
 * fic_cross (fic_mt_cross.h) as T1c-2's sends will. Parts:
 *   1. pipeline: a producer sends unique lists (moved: count 1, crossed) to a consumer that drops them, so every cell is freed by the
 *      consumer into the producer's remote list; the producer's slabs must stay few (no adoption) and the consumer must make none;
 *   2. broadcast: a Dict sent to three consumers while the producer keeps it (marked shared); the last of four drops frees it, on
 *      whatever thread that is;
 *   3. hammer: four threads dup and drop the same shared tree and one of its inner nodes (atomic counts), with drop_shared; the count
 *      must come back exactly;
 *   4. vectors: a Vector passed round a ring of threads, sent while held and let go after the send (the receiver's fic_vector_own
 *      reclaims it by the exclusive rule or copies it, depending on the race; every write must be in the end result); a shared Array
 *      (fic_vec of references) updated by four threads at once (push, set, unique: copies, counts given up atomically) and
 *      Array.repeat of a shared element;
 *   5. sticky global: a Dict made sticky, read, dup'd, dropped and sent by four threads; swept at the end (fic_mt_unstick);
 * T1c-1 review 1 (docs/notes/T1C-1.md):
 *   6. M1: the last holder of a shared object gives it up through fic_drop_shared / fic_rc_lose (the drop specialization of CGen and
 *      the fic_vec_* copies): on the same thread, on another thread, and two holders at once; nothing may stay live;
 *   7. S1: sticky globals whose counts change while sticky: a second global made from the first and stuck later, a Lazy cell whose
 *      force gives up a thunk that holds a sticky node and stores a value that holds another, a reference held and let go meanwhile;
 *      the sweep frees everything once (ASan) and nothing stays live;
 *   8. S2: the uniqueness reads (fic_is_unique, FIC_VECTOR_UNIQUE_AT) of a shared Vector against its atomic counts (TSan);
 *   9. S3: a process record named in a message is marked shared and not walked below; the registry reclaims it by the exclusive rule.
 * At the end every thread has called fic_mt_thread_end; the counters summed must show nothing live, and every slab is given back.
 *
 *   cc -std=c99 -O2 -DFIC_MT -DFIC_RC -I . test_conc.c -pthread [-fsanitize=thread | -fsanitize=address,undefined] */
#define _POSIX_C_SOURCE 200809L
#ifndef FIC_COUNT_OBJECTS
#define FIC_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_vector.h"
#include "fic_mt_cross.h"
#include <pthread.h>

#ifndef SCALE
#  define SCALE 1
#endif

static int bad;
static pthread_mutex_t out_lock = PTHREAD_MUTEX_INITIALIZER;
#define CHECK(what, c) do { int ok_ = (c); pthread_mutex_lock(&out_lock); \
    if (ok_) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } pthread_mutex_unlock(&out_lock); } while (0)
/* a check inside a worker: counted, reported once by main */
static int worker_bad;
#define WCHECK(c) do { if (!(c)) __atomic_store_n(&worker_bad, 1, __ATOMIC_RELAXED); } while (0)

/* ---- a channel of references (unbounded FIFO) ---- */
typedef struct chan { pthread_mutex_t m; pthread_cond_t c; fic_ref *q; size_t head, tail, cap, limit; } chan;   /* limit: 0 = none */
static void chan_init(chan *ch) { pthread_mutex_init(&ch->m, NULL); pthread_cond_init(&ch->c, NULL); ch->q = NULL; ch->head = ch->tail = ch->cap = ch->limit = 0; }
static void chan_free(chan *ch) { pthread_mutex_destroy(&ch->m); pthread_cond_destroy(&ch->c); free(ch->q); }
static void chan_send(chan *ch, fic_ref x) {
  pthread_mutex_lock(&ch->m);
  while (ch->limit != 0 && ch->tail - ch->head >= ch->limit) pthread_cond_wait(&ch->c, &ch->m);
  if (ch->tail == ch->cap) {
    size_t n = ch->tail - ch->head, cap = n * 2 + 16;
    fic_ref *q = (fic_ref *)malloc(cap * sizeof *q);
    if (q == NULL) abort();
    if (n) memcpy(q, ch->q + ch->head, n * sizeof *q);
    free(ch->q); ch->q = q; ch->head = 0; ch->tail = n; ch->cap = cap;
  }
  ch->q[ch->tail++] = x;
  pthread_cond_broadcast(&ch->c);
  pthread_mutex_unlock(&ch->m);
}
static fic_ref chan_recv(chan *ch) {
  fic_ref x;
  pthread_mutex_lock(&ch->m);
  while (ch->head == ch->tail) pthread_cond_wait(&ch->c, &ch->m);
  x = ch->q[ch->head++];
  if (ch->limit != 0) pthread_cond_broadcast(&ch->c);
  pthread_mutex_unlock(&ch->m);
  return x;
}
/* a send as T1c-2 will do it: the sender gives up its reference, the walk moves or marks */
static void send_msg(chan *ch, fic_ref x) { fic_cross(x); chan_send(ch, x); }

/* the end of a worker thread */
static void worker_end(void) { fic_mt_thread_end(); }       /* counters folded; the drop, walk and copy stacks freed */

/* ---- shapes ---- */
static fic_ref mkstr(const char *s) {
  size_t n = strlen(s);
  fic_string *r = (fic_string *)fic_alloc(sizeof(fic_string) + n + 1, FIC_TAG_STRING, 0);
  r->len = r->units = (int64_t)n; r->data = r->bytes;
  memcpy(r->bytes, s, n + 1);
  return &r->h;
}
static fic_ref mknode(fic_ref l, fic_ref r, int64_t k) {    /* a Dict node: { left, right, key, value, color } */
  fic_ref n = (fic_ref)fic_alloc(8 + 16 + 24, 1, 2);
  ((fic_ref *)(n + 1))[0] = l; ((fic_ref *)(n + 1))[1] = r;
  ((int64_t *)(n + 1))[2] = k; ((int64_t *)(n + 1))[3] = k * 3; ((int64_t *)(n + 1))[4] = 0;
  return n;
}
static fic_ref mkdict(int64_t lo, int64_t hi) {
  int64_t m;
  if (lo >= hi) return fic_dup(&fic_nul0);
  m = lo + (hi - lo) / 2;
  return mknode(mkdict(lo, m), mkdict(m + 1, hi), m);
}
static int64_t dict_sum(fic_ref d) {                        /* the sum of the values (recursion: balanced, shallow) */
  if (d->nptr != 2) return 0;
  return ((int64_t *)(d + 1))[3] + dict_sum(((fic_ref *)(d + 1))[0]) + dict_sum(((fic_ref *)(d + 1))[1]);
}
static int64_t dict_expect(int64_t n) { return 3 * (n * (n - 1) / 2); }
static fic_ref mklist(int64_t n, int64_t tag) {             /* n cons cells of a string and a boxed Int */
  fic_ref xs = fic_dup(&fic_nul0);
  char buf[40];
  int64_t i;
  for (i = 0; i < n; i++) {
    fic_ref c = (fic_ref)fic_alloc(8 + 16, 1, 2), b = (fic_ref)fic_alloc(16, 0, 0);
    sprintf(buf, "item %lld of %lld", (long long)i, (long long)tag);
    ((int64_t *)(b + 1))[0] = i;
    ((fic_ref *)(c + 1))[0] = (i & 1) ? mkstr(buf) : b; ((fic_ref *)(c + 1))[1] = xs; xs = c;
    if (i & 1) fic_drop(b);
  }
  return xs;
}
static int64_t list_len(fic_ref xs) { int64_t n = 0; while (xs->nptr == 2) { n++; xs = ((fic_ref *)(xs + 1))[1]; } return n; }

/* ---- 1. pipeline: moved messages, remote free, no adoption ---- */
#define PIPE_MSGS (200 * SCALE)
#define PIPE_LEN 2000
static chan pipe_ch;
static size_t pipe_prod_slabs, pipe_cons_slabs;
static void *pipe_producer(void *arg) {
  int64_t i;
  (void)arg;
  for (i = 0; i < PIPE_MSGS; i++) send_msg(&pipe_ch, mklist(PIPE_LEN, i));
  chan_send(&pipe_ch, NULL);
#ifndef FIC_NO_POOL
  pipe_prod_slabs = fic_slab_count;                     /* (no pool: no slabs, the checks hold trivially) */
#endif
  worker_end();
  return NULL;
}
static void *pipe_consumer(void *arg) {
  fic_ref m;
  (void)arg;
  while ((m = chan_recv(&pipe_ch)) != NULL) { WCHECK(list_len(m) == PIPE_LEN); fic_drop(m); }
#ifndef FIC_NO_POOL
  pipe_cons_slabs = fic_slab_count;                     /* (no pool: no slabs, the checks hold trivially) */
#endif
  worker_end();
  return NULL;
}

/* ---- 2. broadcast: a shared Dict, the last drop on any thread ---- */
#define BC_ROUNDS (100 * SCALE)
#define BC_N 1000
static chan bc_ch[3];
static void *bc_consumer(void *arg) {
  chan *ch = (chan *)arg;
  fic_ref d;
  while ((d = chan_recv(ch)) != NULL) { WCHECK(dict_sum(d) == dict_expect(BC_N)); fic_drop(d); }
  worker_end();
  return NULL;
}
static void *bc_producer(void *arg) {
  int r, k;
  (void)arg;
  for (r = 0; r < BC_ROUNDS; r++) {
    fic_ref d = mkdict(0, BC_N);
    for (k = 0; k < 3; k++) { fic_dup(d); send_msg(&bc_ch[k], d); }      /* kept by the producer: marked shared on the first send */
    WCHECK(dict_sum(d) == dict_expect(BC_N));
    fic_drop(d);
  }
  for (k = 0; k < 3; k++) chan_send(&bc_ch[k], NULL);
  worker_end();
  return NULL;
}

/* ---- 3. hammer: dup and drop of one shared tree from four threads ---- */
#define HAM_ITERS (200000 * SCALE)
static fic_ref ham_root;
static void *hammer(void *arg) {
  int i;
  fic_ref inner = ((fic_ref *)(ham_root + 1))[0];
  (void)arg;
  for (i = 0; i < HAM_ITERS; i++) {
    fic_dup(ham_root); fic_dup(inner); fic_dup(ham_root);
    fic_drop_shared(ham_root);
    fic_drop(inner); fic_drop(ham_root);
  }
  WCHECK(dict_sum(ham_root) == dict_expect(255));
  worker_end();
  return NULL;
}

/* ---- 4. vectors ---- */
#define RING_THREADS 4
#define RING_HOPS (400 * SCALE)
#define RING_LEN 4096
static chan ring_ch[RING_THREADS + 1];                       /* the last: to main */
static size_t ring_reclaimed, ring_copied;
static void *ring_node(void *arg) {
  int me = (int)(intptr_t)arg;
  fic_ref v;
  while ((v = chan_recv(&ring_ch[me])) != NULL) {
    int64_t hop = FIC_VECTOR_AT(v, int64_t, 0);
    fic_ref w = fic_vector_own(v, "ring");                   /* the exclusive rule, or a copy when the sender still holds it */
    __atomic_fetch_add(w == v ? &ring_reclaimed : &ring_copied, 1, __ATOMIC_RELAXED);
    if (FIC_VECTOR_UNIQUE_AT(w, 1 + hop % (RING_LEN - 1))) FIC_VECTOR_AT(w, int64_t, 1 + hop % (RING_LEN - 1)) += 1;
    else WCHECK(0);
    FIC_VECTOR_AT(w, int64_t, 0) = hop + 1;
    if (hop + 1 == RING_HOPS) send_msg(&ring_ch[RING_THREADS], w);   /* done: to main (moved, count 1) */
    else { fic_dup(w); send_msg(&ring_ch[(me + 1) % RING_THREADS], w); fic_drop(w); }   /* send while holding, then let go */
  }
  worker_end();
  return NULL;
}

#define ARR_THREADS 4
#define ARR_ITERS (2000 * SCALE)
static fic_ref arr_shared;                                   /* an Array (fic_vec) of 64 boxed Ints, shared */
static void *arr_worker(void *arg) {
  int i;
  (void)arg;
  for (i = 0; i < ARR_ITERS; i++) {
    fic_ref x = (fic_ref)fic_alloc(16, 0, 0), y, a, b, c, rep;
    ((int64_t *)(x + 1))[0] = -1;
    fic_dup(arr_shared);
    a = fic_vec_push(arr_shared, &x);                        /* shared: a copy, the shared count given up atomically */
    WCHECK(a != arr_shared && FIC_VEC(a)->len == 65 && a->rc == 1);
    fic_dup(arr_shared);
    y = (fic_ref)fic_alloc(16, 0, 0); ((int64_t *)(y + 1))[0] = -2;
    b = fic_vec_set(arr_shared, i % 64, &y);
    WCHECK(b != arr_shared && ((int64_t *)(*(fic_ref *)fic_vec_at(b, i % 64) + 1))[0] == -2);
    fic_dup(arr_shared);
    c = fic_vec_unique(arr_shared);
    WCHECK(c != arr_shared && ((int64_t *)(*(fic_ref *)fic_vec_at(c, 7) + 1))[0] == 7);
    fic_dup(*(fic_ref *)fic_vec_at(arr_shared, 5));
    rep = fic_vec_repeat(8, fic_vec_at(arr_shared, 5), sizeof(fic_word), FIC_TAG_VEC_REF);   /* 7 more counts on a shared element */
    fic_drop(a); fic_drop(b); fic_drop(c); fic_drop(rep);
  }
  worker_end();
  return NULL;
}

/* ---- 5. sticky global ---- */
#define GL_ITERS (20000 * SCALE)
static fic_ref global_dict;
static chan gl_ch;
static void *gl_reader(void *arg) {
  int i;
  int send = arg != NULL;
  for (i = 0; i < GL_ITERS; i++) {
    fic_ref l = ((fic_ref *)(global_dict + 1))[0];
    fic_dup(global_dict); fic_dup(l);
    if ((i & 255) == 0) WCHECK(dict_sum(global_dict) == dict_expect(511));
    if (send && (i & 63) == 0) {                             /* a message that holds the global: the walk stops at it */
      fic_ref p = (fic_ref)fic_alloc(8 + 16, 0, 2);
      ((fic_ref *)(p + 1))[0] = fic_dup(global_dict); ((fic_ref *)(p + 1))[1] = mkstr("with the global");
      send_msg(&gl_ch, p);
    }
    fic_drop(l); fic_drop(global_dict);
  }
  if (send) chan_send(&gl_ch, NULL);
  worker_end();
  return NULL;
}
static void *gl_sink(void *arg) {
  fic_ref m;
  int ends = 0;
  (void)arg;
  while (ends < 2) { if ((m = chan_recv(&gl_ch)) == NULL) ends++; else fic_drop(m); }
  worker_end();
  return NULL;
}

/* ---- T1c-1 review 1 ---- */
/* the live count of the program: this thread's plus the folded counters of the threads that ended */
static size_t live_now(void) { fic_mt_stats_collect(); return fic_live_objects; }
static fic_ref mkbox(int64_t i) { fic_ref b = (fic_ref)fic_alloc(16, 0, 0); ((int64_t *)(b + 1))[0] = i; return b; }
static fic_ref mkarray(int64_t n) {                         /* an Array (fic_vec) of n boxed Ints */
  fic_ref a = fic_vec_new(n, sizeof(fic_word), FIC_TAG_VEC_REF);
  int64_t i;
  for (i = 0; i < n; i++) { fic_ref b = mkbox(i); memcpy(fic_vec_at(a, i), &b, sizeof b); }
  FIC_VEC(a)->len = n;
  return a;
}
/* `case x of h :: t`, as CGen's drop specialization writes it (Ficus.Mono.CGen.Values.specCode, no reuse token; MT: FIC_RC_READ) */
static void spec_take(fic_ref x, fic_ref *h, fic_ref *t) {
  fic_ref *f = (fic_ref *)(x + 1);
  if (FIC_RC_READ(x) == 1) { *h = f[0]; *t = f[1]; fic_free_obj(x); }
  else { *h = fic_dup(f[0]); *t = fic_dup(f[1]); fic_drop_shared(x); }
}
/* the list of mklist taken apart cell by cell; the sum of its boxed Ints (the odd cells hold strings) */
static int64_t list_take_sum(fic_ref xs) {
  int64_t s = 0;
  while (xs->nptr == 2) {
    fic_ref h, t;
    spec_take(xs, &h, &t);
    if (h->tag == 0) s += ((int64_t *)(h + 1))[0];
    fic_drop(h); xs = t;
  }
  fic_drop(xs);
  return s;
}
static int64_t list_take_sum_expect(int64_t n) { int64_t s = 0, i; for (i = 0; i < n; i += 2) s += i; return s; }
#define M1_LEN 1000
#define M1_MSGS (100 * SCALE)
#define M1_RACES (2000 * SCALE)
static chan m1_ch;
static void *m1_sender(void *arg) {
  int i;
  (void)arg;
  for (i = 0; i < M1_MSGS; i++) { fic_ref xs = mklist(M1_LEN, i); fic_dup(xs); send_msg(&m1_ch, xs); fic_drop(xs); }   /* let go after the send */
  chan_send(&m1_ch, NULL);
  worker_end();
  return NULL;
}
static void *m1_receiver(void *arg) {
  fic_ref m;
  (void)arg;
  while ((m = chan_recv(&m1_ch)) != NULL) WCHECK(list_take_sum(m) == list_take_sum_expect(M1_LEN));
  worker_end();
  return NULL;
}
static pthread_barrier_t m1_bar; static fic_ref m1_cell;
static void *m1_racer(void *arg) {
  fic_ref h, t;
  (void)arg;
  pthread_barrier_wait(&m1_bar);
  spec_take(m1_cell, &h, &t);
  fic_drop(h); fic_drop(t);
  worker_end();
  return NULL;
}
static fic_ref s2_vec;
static void *s2_reader(void *arg) {
  int i;
  (void)arg;
  for (i = 0; i < 100000 * SCALE; i++) {
    fic_dup(s2_vec);
    WCHECK(!fic_is_unique(s2_vec) && !FIC_VECTOR_UNIQUE_AT(s2_vec, 0));
    fic_drop(s2_vec);
  }
  worker_end();
  return NULL;
}

static void run(int n, void *(*fs[])(void *), void *args[]) {
  pthread_t t[8];
  int i;
  for (i = 0; i < n; i++) if (pthread_create(&t[i], NULL, fs[i], args[i]) != 0) abort();
  for (i = 0; i < n; i++) if (pthread_join(t[i], NULL) != 0) abort();
}

int main(void) {
  char what[160];
  /* 1 */
  {
    void *(*fs[2])(void *) = { pipe_producer, pipe_consumer };
    void *args[2] = { NULL, NULL };
    chan_init(&pipe_ch); pipe_ch.limit = 4;                  /* the producer waits for the consumer: memory stays bounded */
    run(2, fs, args);
    chan_free(&pipe_ch);
    sprintf(what, "pipeline: %d lists of %d cells freed by the consumer", PIPE_MSGS, PIPE_LEN);
    CHECK(what, !worker_bad);
    CHECK("pipeline: the consumer made no slab (no adoption)", pipe_cons_slabs == 0);
    CHECK("pipeline: the producer reused its cells (slabs at most 4)", pipe_prod_slabs <= 4);
  }
  /* 2 */
  {
    void *(*fs[4])(void *) = { bc_producer, bc_consumer, bc_consumer, bc_consumer };
    void *args[4] = { NULL, &bc_ch[0], &bc_ch[1], &bc_ch[2] };
    int k;
    for (k = 0; k < 3; k++) chan_init(&bc_ch[k]);
    run(4, fs, args);
    for (k = 0; k < 3; k++) chan_free(&bc_ch[k]);
    CHECK("broadcast: a shared Dict read by four threads, freed by the last drop", !worker_bad);
  }
  /* 3 */
  {
    void *(*fs[4])(void *) = { hammer, hammer, hammer, hammer };
    void *args[4] = { NULL, NULL, NULL, NULL };
    ham_root = mkdict(0, 255);
    fic_dup(ham_root); fic_cross(ham_root); fic_drop(ham_root);      /* shared, one holder (main) */
    run(4, fs, args);
    CHECK("hammer: dup and drop from four threads", !worker_bad);
    CHECK("hammer: the shared count is back to one holder", ham_root->rc == (FIC_SHARED | 1u));
    CHECK("hammer: the inner node's count is back", ((fic_ref *)(ham_root + 1))[0]->rc == (FIC_SHARED | 1u));
    CHECK("hammer: the exclusive rule takes it back", fic_excl_reclaim(ham_root) && ham_root->rc == 1);
    fic_drop(ham_root);
  }
  /* 4 */
  {
    void *(*fs[RING_THREADS])(void *);
    void *args[RING_THREADS];
    fic_ref v = fic_vector_new(RING_LEN, 8, NULL), w;
    int64_t i, sum = 0;
    int k;
    for (i = 0; i < RING_LEN; i++) FIC_VECTOR_AT(v, int64_t, i) = 0;
    FIC_VECTOR(v)->len = RING_LEN;
    for (k = 0; k <= RING_THREADS; k++) chan_init(&ring_ch[k]);
    for (k = 0; k < RING_THREADS; k++) { fs[k] = ring_node; args[k] = (void *)(intptr_t)k; }
    send_msg(&ring_ch[0], v);
    {
      pthread_t t[RING_THREADS];
      for (k = 0; k < RING_THREADS; k++) if (pthread_create(&t[k], NULL, fs[k], args[k]) != 0) abort();
      w = chan_recv(&ring_ch[RING_THREADS]);
      for (k = 0; k < RING_THREADS; k++) chan_send(&ring_ch[k], NULL);
      for (k = 0; k < RING_THREADS; k++) if (pthread_join(t[k], NULL) != 0) abort();
    }
    for (k = 0; k <= RING_THREADS; k++) chan_free(&ring_ch[k]);
    for (i = 1; i < RING_LEN; i++) sum += FIC_VECTOR_AT(w, int64_t, i);
    sprintf(what, "vector ring: %d hops over %d threads, every write kept", RING_HOPS, RING_THREADS);
    CHECK(what, !worker_bad && FIC_VECTOR_AT(w, int64_t, 0) == RING_HOPS && sum == RING_HOPS && w->rc == 1);
    CHECK("vector ring: each hop reclaimed or copied", ring_reclaimed + ring_copied == RING_HOPS);
    fic_drop(w);
  }
  {
    void *(*fs[ARR_THREADS])(void *);
    void *args[ARR_THREADS];
    int64_t i;
    int k;
    arr_shared = fic_vec_new(64, sizeof(fic_word), FIC_TAG_VEC_REF);
    for (i = 0; i < 64; i++) {
      fic_ref b = (fic_ref)fic_alloc(16, 0, 0);
      ((int64_t *)(b + 1))[0] = i;
      memcpy(fic_vec_at(arr_shared, i), &b, sizeof b);
    }
    FIC_VEC(arr_shared)->len = 64;
    fic_dup(arr_shared); fic_cross(arr_shared); fic_drop(arr_shared);  /* shared, main holds it */
    for (k = 0; k < ARR_THREADS; k++) { fs[k] = arr_worker; args[k] = NULL; }
    run(ARR_THREADS, fs, args);
    CHECK("shared Array: push, set, unique and repeat from four threads", !worker_bad);
    CHECK("shared Array: its count and an element's are back", arr_shared->rc == (FIC_SHARED | 1u)
          && (*(fic_ref *)fic_vec_at(arr_shared, 5))->rc == (FIC_SHARED | 1u));
    fic_drop(arr_shared);
  }
  /* 5 */
  {
    void *(*fs[5])(void *) = { gl_reader, gl_reader, gl_reader, gl_reader, gl_sink };
    void *args[5] = { NULL, NULL, &gl_ch, &gl_ch, NULL };
    global_dict = mkdict(0, 511);
    fic_mt_stick(&global_dict, 1);
    CHECK("sticky global: every node sticky", FIC_IS_STICKY(global_dict) && FIC_IS_STICKY(((fic_ref *)(global_dict + 1))[1]) && !FIC_IS_STATIC(global_dict)
          && FIC_IS_STATIC(&fic_nul0));
    chan_init(&gl_ch);
    run(5, fs, args);
    chan_free(&gl_ch);
    CHECK("sticky global: read, dup'd, dropped and sent by four threads", !worker_bad && global_dict->rc == (FIC_IMMORTAL | 1u));
    { size_t before = live_now();
      fic_mt_unstick(&global_dict, 1);
      CHECK("sticky global: the sweep frees the 511 nodes", before - live_now() == 511); }
  }
  /* 6 */
  {
    size_t before = live_now();
    fic_ref xs = mklist(M1_LEN, 1);
    fic_dup(xs); fic_cross(xs); fic_drop(xs);                       /* every cell FIC_SHARED | 1: one holder */
    WCHECK(list_take_sum(xs) == list_take_sum_expect(M1_LEN));
    CHECK("M1: the last holder takes a shared list apart (drop specialization), same thread: nothing live", !worker_bad && live_now() == before);
  }
  {
    size_t before = live_now();
    void *(*fs[2])(void *) = { m1_sender, m1_receiver };
    void *args[2] = { NULL, NULL };
    chan_init(&m1_ch); m1_ch.limit = 4;
    run(2, fs, args);
    chan_free(&m1_ch);
    CHECK("M1: the receiving thread is the last holder (sender let go after the send): nothing live", !worker_bad && live_now() == before);
  }
  {
    size_t before = live_now();
    fic_ref a = mkarray(16), x = mkbox(-1), r;
    fic_dup(a); fic_cross(a); fic_drop(a); r = fic_vec_push(a, &x); fic_drop(r);
    a = mkarray(16); x = mkbox(-2); fic_dup(a); fic_cross(a); fic_drop(a); r = fic_vec_set(a, 3, &x); fic_drop(r);
    a = mkarray(16); fic_dup(a); fic_cross(a); fic_drop(a); r = fic_vec_unique(a); fic_drop(r);
    a = mkarray(16); fic_dup(a); fic_cross(a); fic_drop(a); r = fic_vec_append(a, mkarray(4)); fic_drop(r);
    CHECK("M1: push, set, unique and append of an Array with one flagged holder: nothing live", live_now() == before);
  }
  {
    size_t before = live_now();
    void *(*fs[2])(void *) = { m1_racer, m1_racer };
    void *args[2] = { NULL, NULL };
    int k;
    for (k = 0; k < M1_RACES; k++) {
      m1_cell = mknode(mkbox(k), fic_dup(&fic_nul0), k); fic_dup(m1_cell); fic_dup(m1_cell);
      fic_cross(m1_cell); fic_drop(m1_cell);                       /* FIC_SHARED | 2: two holders */
      pthread_barrier_init(&m1_bar, NULL, 2);
      run(2, fs, args);
      pthread_barrier_destroy(&m1_bar);
    }
    sprintf(what, "M1: two holders take a shared cell apart at once, %d rounds: nothing live", M1_RACES);
    CHECK(what, !worker_bad && live_now() == before);
  }
  /* 7 */
  {
    size_t before = live_now();
    fic_ref g[3], lz, thunk, keep;
    g[0] = mkdict(0, 63);
    lz = (fic_ref)fic_alloc(sizeof(fic_hdr) + 16, FIC_MT_TAG_LAZY, 1);     /* a Lazy cell { slot, state } in THUNK state */
    thunk = mknode(fic_dup(((fic_ref *)(g[0] + 1))[0]), fic_dup(&fic_nul0), 1);    /* the thunk holds part of g0 (counted) */
    ((fic_ref *)(lz + 1))[0] = thunk; ((int64_t *)(lz + 1))[1] = 0;
    g[1] = mknode(fic_dup(g[0]), lz, 2);                            /* a global holding g0 and the cell */
    fic_mt_stick(g, 2);
    /* T1c-2: what is below the cell is marked shared too (any domain may force it), not sticky */
    CHECK("S1: the Lazy cell is shared, not sticky, and so is its thunk", lz->rc == (FIC_SHARED | 1u) && thunk->rc == (FIC_SHARED | 1u));
    g[2] = mknode(fic_dup(((fic_ref *)(g[0] + 1))[1]), fic_dup(&fic_nul0), 3);    /* a later global: an uncounted reference into g0 */
    fic_mt_stick(&g[2], 1);
    keep = fic_dup(((fic_ref *)(g[0] + 1))[1]);                      /* held and let go while sticky */
    ((fic_ref *)(lz + 1))[0] = mknode(fic_dup(((fic_ref *)(g[0] + 1))[1]), fic_dup(&fic_nul0), 4);   /* the force: the value, */
    fic_mt_share(((fic_ref *)(lz + 1))[0]);                          /* marked shared as the CAS force does (fic_mt_lazy.h) */
    lz->nptr = 1; fic_drop(thunk);                                   /* ... and the thunk dies, giving up a sticky node */
    fic_drop(keep);
    fic_mt_unstick(g, 3);
    CHECK("S1: the sweep after a force and a late global: nothing live", live_now() == before);
  }
  /* 8 */
  {
    void *(*fs[2])(void *) = { s2_reader, s2_reader };
    void *args[2] = { NULL, NULL };
    s2_vec = fic_vector_new(8, 8, NULL); FIC_VECTOR(s2_vec)->len = 8;
    fic_dup(s2_vec); fic_cross(s2_vec); fic_drop(s2_vec);
    run(2, fs, args);
    CHECK("S2: uniqueness reads of a shared Vector from two threads: never unique", !worker_bad && s2_vec->rc == (FIC_SHARED | 1u));
    fic_drop(s2_vec);
  }
  /* 9 */
  {
    size_t before = live_now();
    fic_ref box = mkbox(9), rec = (fic_ref)fic_alloc(sizeof(fic_hdr) + 8, FIC_MT_TAG_CPROC, 1), msg;
    ((fic_ref *)(rec + 1))[0] = box;                                 /* the record's mailbox, say: local to its owner */
    msg = mknode(fic_dup(rec), fic_dup(&fic_nul0), 9);               /* a Pid in a message; the registry keeps `rec` */
    fic_cross(msg);
    CHECK("S3: the record is marked shared, the walk does not go below it", rec->rc == (FIC_SHARED | 2u) && box->rc == 1
          && (box->cls & FIC_CLS_CROSSED) == 0 && (rec->cls & FIC_CLS_CROSSED) != 0);
    fic_drop(msg);                                                   /* the receiver lets go: the registry is the last holder */
    CHECK("S3: the registry reclaims it by the exclusive rule", FIC_RC_EXCL(rec) && rec->rc == 1);
    fic_drop(rec);
    CHECK("S3: nothing live", live_now() == before);
  }
  fic_mt_stats_collect();
  CHECK("nothing live in the sum of the threads' counters", fic_live_objects == 0);
#ifndef FIC_NO_POOL
  fic_mt_pool_release_all();
#endif
  fic_shutdown();
  return bad;
}
