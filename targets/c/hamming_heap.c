/* hamming_heap.c -- VARIANT A (records are heap objects) -- what the Ficcus compiler should emit for Hamming.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 hamming_heap.c -o hamming_heap
 *
 * Assumed compiler passes:
 *   1. monomorphization by representation class: `Queue a` is only used with a = LogRep,
 *      a reference, so it is one copy; LogRep and Queue are records with unboxed fields;
 *   2. lambda lifting and self tail calls turned into loops (worker);
 *   3. Perceus reference counting: owned parameters are consumed, read-only parameters
 *      are borrowed (const), a shared value is duplicated before each extra use;
 *   4. reuse: a record update of a uniquely referenced record overwrites it in place,
 *      a shared one is copied first (copy on write); Array.set of a unique vector is in place;
 *   5. inlining of peekQueue and elimination of the Maybe it returns (a NULL result
 *      stands for Nothing, a borrowed pointer for Just);
 *   6. a top level function used as a value (mult2, mult3) is a plain C function pointer,
 *      with no heap closure because it captures nothing;
 *   7. top level constants (`one`) are static immortal objects.
 */
#include <stdio.h>
#include <time.h>
#include "ficrt_heap.h"

const int NUMLOOPS = 1000;

/* ---- LogRep = { log2 : Float, twos : Int, threes : Int, fives : Int } ------------- */
typedef struct LogRep { fic_hdr h; double log2; int64_t twos, threes, fives; } LogRep;
#define TAG_LOGREP 0

static LogRep one_ = { { FIC_IMMORTAL, TAG_LOGREP, 0 }, 1.0, 0, 0, 0 };

static const double lg2 = 1.0, lg3 = 1.584962500721156, lg5 = 2.321928094887362;

#define DUP_LOGREP(p) ((LogRep *)fic_dup(&(p)->h))
#define DROP_LOGREP(p) fic_drop(&(p)->h)

static LogRep *logrep_unique(LogRep *l) {          /* copy on write */
  if (l->h.rc == 1) return l;
  LogRep *c = (LogRep *)fic_alloc(sizeof(LogRep), TAG_LOGREP, 0);
  c->log2 = l->log2; c->twos = l->twos; c->threes = l->threes; c->fives = l->fives;
  l->h.rc--;                                       /* shared, so this cannot reach zero */
  return c;
}

static LogRep *mult2(LogRep *l) { l = logrep_unique(l); l->log2 += lg2; l->twos += 1; return l; }
static LogRep *mult3(LogRep *l) { l = logrep_unique(l); l->log2 += lg3; l->threes += 1; return l; }
static LogRep *mult5(LogRep *l) { l = logrep_unique(l); l->log2 += lg5; l->fives += 1; return l; }

/* xpnd x m r by squaring; m*m may wrap in the last (unused) step, as 64 bit Int does */
static int64_t xpnd(int64_t x, int64_t m, int64_t r) {
  while (x > 0) {
    if ((x & 1) != 0) r = FIC_MUL64(m, r);
    m = FIC_MUL64(m, m);
    x >>= 1;
  }
  return r;
}

static int64_t logrepToNum(const LogRep *l) {      /* borrowed */
  return xpnd(l->fives, 5, xpnd(l->threes, 3, xpnd(l->twos, 2, 1)));
}

/* ---- Queue a = { front : Int, back : Int, size : Int, arr : Array a } ---------------
   one reference field (arr) first, then the three scalars. */
typedef struct Queue { fic_hdr h; fic_ref arr; int64_t front, back, size; } Queue;
#define TAG_QUEUE 0

static Queue *initQueue(LogRep *x) {               /* consumes x */
  Queue *q = (Queue *)fic_alloc(sizeof(Queue), TAG_QUEUE, 1);
  q->arr = fic_vec_repeat(16, &x->h);
  q->front = 0; q->back = 1; q->size = 16;
  return q;
}

static Queue *queue_unique(Queue *q) {             /* copy on write */
  if (q->h.rc == 1) return q;
  Queue *c = (Queue *)fic_alloc(sizeof(Queue), TAG_QUEUE, 1);
  c->arr = fic_dup(q->arr);
  c->front = q->front; c->back = q->back; c->size = q->size;
  q->h.rc--;
  return c;
}

/* peekQueue inlined, Maybe removed: NULL = Nothing, otherwise borrowed from the queue */
static const LogRep *queue_peek(const Queue *q) { return (const LogRep *)fic_vec_get(q->arr, q->front); }

static Queue *pushQueue(LogRep *x, Queue *q) {     /* consumes x and q */
  if (q->back == q->front) {                       /* full: double the buffer */
    fic_ref svarr = fic_vec_slice(q->arr, q->front, q->size);
    fic_ref fill = fic_vec_repeat(q->front, fic_dup(&x->h));
    fic_ref mid = fic_vec_append(fill, svarr);
    q = queue_unique(q);
    q->arr = fic_vec_append(q->arr, mid);          /* q.arr ++ (repeat front x ++ svarr) */
    q->front = q->front + q->size;                 /* uses the old size */
    q->size = q->size * 2;
  }
  {
    int64_t newBack = (q->back >= q->size - 1) ? 0 : q->back + 1;
    q = queue_unique(q);
    q->arr = fic_vec_set(q->arr, q->back, &x->h);  /* in place when the vector is unique */
    q->back = newBack;
  }
  return q;
}

static Queue *replaceQueueWith(LogRep *(*f)(LogRep *), Queue *q) { /* consumes q */
  const LogRep *xb = queue_peek(q);
  if (xb == NULL) return q;                        /* Nothing -> q */
  {
    LogRep *x = DUP_LOGREP((LogRep *)xb);
    int64_t newFront = (q->front >= q->size - 1) ? 0 : q->front + 1;
    int64_t newBack = (q->back >= q->size - 1) ? 0 : q->back + 1;
    q = queue_unique(q);
    q->arr = fic_vec_set(q->arr, q->back, &f(x)->h);
    q->front = newFront; q->back = newBack;
  }
  return q;
}

/* ---- countHamsTo: worker bigq smlq fvs hd cnt as a loop; all four values are owned ---- */
static int64_t countHamsTo(int64_t n) {
  Queue *bigq = initQueue(mult2(DUP_LOGREP(&one_)));
  Queue *smlq = initQueue(mult3(DUP_LOGREP(&one_)));
  LogRep *fvs = mult5(DUP_LOGREP(&one_));
  LogRep *hd = DUP_LOGREP(&one_);
  int64_t cnt = 0;
  for (;;) {
    if (logrepToNum(hd) > n) break;
    {
      const LogRep *b = queue_peek(bigq), *s = queue_peek(smlq);   /* borrowed */
      if (b == NULL || s == NULL) continue;        /* "never happens" in the Elm source */
      {
        double min23 = (b->log2 < s->log2) ? b->log2 : s->log2;
        if (min23 > fvs->log2) {
          LogRep *f2 = mult2(DUP_LOGREP(fvs));     /* fvs is used four times: three dups */
          LogRep *f3 = mult3(DUP_LOGREP(fvs));
          LogRep *f5 = mult5(DUP_LOGREP(fvs));
          bigq = pushQueue(f2, bigq);
          smlq = pushQueue(f3, smlq);
          DROP_LOGREP(hd); hd = fvs; fvs = f5;
        } else if (b->log2 < s->log2) {
          LogRep *nh = DUP_LOGREP((LogRep *)b);    /* dup before the queue changes */
          bigq = replaceQueueWith(mult2, bigq);
          DROP_LOGREP(hd); hd = nh;
        } else {
          LogRep *nh = DUP_LOGREP((LogRep *)s);
          LogRep *m2 = mult2(DUP_LOGREP((LogRep *)s));
          bigq = pushQueue(m2, bigq);
          smlq = replaceQueueWith(mult3, smlq);
          DROP_LOGREP(hd); hd = nh;
        }
        cnt = cnt + 1;
      }
    }
  }
  fic_drop(&bigq->h); fic_drop(&smlq->h); DROP_LOGREP(fvs); DROP_LOGREP(hd);
  return cnt;
}

int main(void) {
  volatile int64_t limit = 9007199254740991LL;     /* 2 ^ 53 - 1 */
  int64_t n = limit, answer, sink = 0;
  size_t allocs;
  int i;
  clock_t strt, stop;
  printf("Running...");
  answer = countHamsTo(n);
  allocs = fic_total_allocs;
  strt = clock();
  for (i = 0; i < NUMLOOPS; ++i) sink += countHamsTo(limit);
  stop = clock();
  printf("\r\nFound %lld Hamming numbers to %lld inclusive.\r\n", (long long)answer, (long long)n);
  printf("(%d loops in %ld milliseconds, check %lld; %zu allocations per run, %zu objects still live)\r\n",
         NUMLOOPS, (long)((stop - strt) * 1000L / CLOCKS_PER_SEC), (long long)sink, allocs,
         fic_live_objects);
  return fic_live_objects == 0 ? 0 : 1;
}
