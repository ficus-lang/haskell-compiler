/* hamming.c -- what the Ficcus compiler should emit for Hamming.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 hamming.c -o hamming
 *
 * Records are C structs with value semantics (see ficrt.h); only vectors and custom types
 * are heap objects. Assumed compiler passes:
 *   1. monomorphization by representation class: `Queue a` is only used with a = LogRep,
 *      a 32 byte record of numbers, so the vector holds LogRep values inline (a RAW vector,
 *      no references inside, nothing to drop per element);
 *   2. lambda lifting and self tail calls turned into loops (worker);
 *   3. Perceus reference counting for the references that remain (the vector inside each
 *      Queue): a Queue value owns one count on its vector, passing it on moves that count,
 *      and a shared vector is copied by the first Array.set (copy on write);
 *   4. inlining of peekQueue and elimination of the Maybe it returns (a NULL result
 *      stands for Nothing, a borrowed pointer into the vector for Just);
 *   5. a top level function used as a value (mult2, mult3) is a plain C function pointer
 *      (no heap closure, it captures nothing); top level constants are static values.
 * Record updates need no uniqueness test at all: they change the local copy.
 */
#include <stdio.h>
#include <time.h>
#include "ficrt.h"

const int NUMLOOPS = 1000;

/* ---- LogRep = { log2 : Float, twos : Int, threes : Int, fives : Int } ------------- */
typedef struct LogRep { double log2; int64_t twos, threes, fives; } LogRep;

static const LogRep one = { 1.0, 0, 0, 0 };
static const double lg2 = 1.0, lg3 = 1.584962500721156, lg5 = 2.321928094887362;

static LogRep mult2(LogRep l) { l.log2 += lg2; l.twos += 1; return l; }
static LogRep mult3(LogRep l) { l.log2 += lg3; l.threes += 1; return l; }
static LogRep mult5(LogRep l) { l.log2 += lg5; l.fives += 1; return l; }

/* xpnd x m r by squaring; m*m may wrap in the last (unused) step, as 64 bit Int does */
static int64_t xpnd(int64_t x, int64_t m, int64_t r) {
  while (x > 0) {
    if ((x & 1) != 0) r = FIC_MUL64(m, r);
    m = FIC_MUL64(m, m);
    x >>= 1;
  }
  return r;
}

static int64_t logrepToNum(const LogRep *l) {
  return xpnd(l->fives, 5, xpnd(l->threes, 3, xpnd(l->twos, 2, 1)));
}

/* ---- Queue a = { front : Int, back : Int, size : Int, arr : Array a } ---------------
   a value; the one reference it holds (arr) is owned by whoever holds the Queue. */
typedef struct Queue { fic_ref arr; int64_t front, back, size; } Queue;

static Queue initQueue(LogRep x) {
  Queue q;
  q.arr = fic_vec_repeat(16, &x, sizeof x, FIC_TAG_VEC_RAW);
  q.front = 0; q.back = 1; q.size = 16;
  return q;
}

/* peekQueue inlined, Maybe removed: NULL = Nothing, otherwise borrowed from the vector */
static const LogRep *queue_peek(const Queue *q) { return (const LogRep *)fic_vec_get(q->arr, q->front); }

static Queue pushQueue(LogRep x, Queue q) {        /* consumes q (moves its vector) */
  if (q.back == q.front) {                         /* full: double the buffer */
    fic_ref svarr = fic_vec_slice(q.arr, q.front, q.size);
    fic_ref fill = fic_vec_repeat(q.front, &x, sizeof x, FIC_TAG_VEC_RAW);
    fic_ref mid = fic_vec_append(fill, svarr);
    q.arr = fic_vec_append(q.arr, mid);            /* q.arr ++ (repeat front x ++ svarr) */
    q.front = q.front + q.size;                    /* uses the old size */
    q.size = q.size * 2;
  }
  {
    int64_t newBack = (q.back >= q.size - 1) ? 0 : q.back + 1;
    q.arr = fic_vec_set(q.arr, q.back, &x);        /* in place when the vector is unique */
    q.back = newBack;
  }
  return q;
}

static Queue replaceQueueWith(LogRep (*f)(LogRep), Queue q) {
  const LogRep *xb = queue_peek(&q);
  if (xb == NULL) return q;                        /* Nothing -> q */
  {
    LogRep x = f(*xb);                             /* copy out of the vector, then update */
    int64_t newFront = (q.front >= q.size - 1) ? 0 : q.front + 1;
    int64_t newBack = (q.back >= q.size - 1) ? 0 : q.back + 1;
    q.arr = fic_vec_set(q.arr, q.back, &x);
    q.front = newFront; q.back = newBack;
  }
  return q;
}

/* ---- countHamsTo: worker bigq smlq fvs hd cnt as a loop ---------------------------------- */
static int64_t countHamsTo(int64_t n) {
  Queue bigq = initQueue(mult2(one)), smlq = initQueue(mult3(one));
  LogRep fvs = mult5(one), hd = one;
  int64_t cnt = 0;
  for (;;) {
    if (logrepToNum(&hd) > n) break;
    {
      const LogRep *b = queue_peek(&bigq), *s = queue_peek(&smlq);  /* borrowed */
      if (b == NULL || s == NULL) continue;        /* "never happens" in the Elm source */
      {
        double min23 = (b->log2 < s->log2) ? b->log2 : s->log2;
        if (min23 > fvs.log2) {
          bigq = pushQueue(mult2(fvs), bigq);
          smlq = pushQueue(mult3(fvs), smlq);
          hd = fvs; fvs = mult5(fvs);
        } else if (b->log2 < s->log2) {
          LogRep nh = *b;                          /* copy before the queue changes */
          bigq = replaceQueueWith(mult2, bigq);
          hd = nh;
        } else {
          LogRep nh = *s;
          bigq = pushQueue(mult2(nh), bigq);
          smlq = replaceQueueWith(mult3, smlq);
          hd = nh;
        }
        cnt = cnt + 1;
      }
    }
  }
  fic_drop(bigq.arr); fic_drop(smlq.arr);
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
