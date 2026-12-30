/* fibonacci.c -- what the Ficcus compiler should emit for Fibonacci.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 fibonacci.c -o fibonacci
 *
 * Elm source:   countFibsTo n = let worker f s cnt = if f > n then cnt
 *                                                    else worker s (f + s) (cnt + 1)
 *                               in worker 0 1 0
 * Assumed compiler passes: monomorphization (the number type is Int because the
 * program prints it with String.fromInt, so it is a 64 bit Int, not a Word64),
 * lambda lifting of `worker`, and a self tail call turned into a loop. No heap
 * objects are needed, so there is no reference counting at all.
 */
#include <stdio.h>
#include <time.h>
#include "ficrt.h"

const int NUMLOOPS = 1000000;

/* Int ^ Int by repeated squaring, wrapping like every Int operation. */
static int64_t fic_ipow(int64_t b, int64_t e) {
  int64_t r = 1;
  while (e > 0) { if (e & 1) r = FIC_MUL64(r, b); b = FIC_MUL64(b, b); e >>= 1; }
  return r;
}

static int64_t countFibsTo(int64_t n) {
  int64_t f = 0, s = 1, cnt = 0;
  for (;;) {
    if (f > n) return cnt;
    { int64_t t = FIC_ADD64(f, s); f = s; s = t; cnt = FIC_ADD64(cnt, 1); }
  }
}

int main(void) {
  volatile int64_t limit = FIC_ADD64(fic_ipow(2, 53), -1); /* 2 ^ 53 - 1 */
  int64_t n = limit, answer = countFibsTo(n), sink = 0;
  int i;
  clock_t strt, stop;
  printf("Running...");
  strt = clock();
  for (i = 0; i < NUMLOOPS; ++i) sink += countFibsTo(limit);
  stop = clock();
  printf("\r\nFound %lld Fibonacci numbers to %lld inclusive.\r\n", (long long)answer, (long long)n);
  printf("(%d loops in %ld milliseconds, check %lld)\r\n", NUMLOOPS,
         (long)((stop - strt) * 1000L / CLOCKS_PER_SEC), (long long)sink);
  return 0;
}
