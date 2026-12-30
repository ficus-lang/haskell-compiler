/* fannkuch.c -- what the Ficcus compiler should emit for Fannkuch.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 fannkuch.c -o fannkuch
 *
 * The three Arrays of Int are RAW vectors of int64. The Elm `flips 0 perm1` passes perm1 to a
 * function that updates it: perm1 is still alive (the caller uses it afterwards), so the
 * first Array.set makes one copy (copy on write) and every later set is in place; a
 * permutation that starts with 0 never writes and never copies. `rotate` and `setCounts`
 * update their argument, which is unique, so they work in place. The self tail calls are
 * loops and the get/set bounds tests are hoisted: the loops stay inside the vectors.
 */
#include <stdio.h>
#include <time.h>
#include "ficrt.h"

#ifndef NUMLOOPS
#define NUMLOOPS 5
#endif

static int64_t SIZE = 10;

static int64_t flips(const fic_ref perm1) {
  int64_t cnt = 0, k = ((const int64_t *)FIC_VEC(perm1)->data)[0];
  if (k != 0) {
    fic_ref p = perm1;
    int64_t *d;
    p->rc++;                                  /* the Elm passes perm1 and keeps it */
    p = fic_vec_unique(p);                    /* first write: shared, so copy once */
    d = (int64_t *)FIC_VEC(p)->data;
    while ((k = d[0]) != 0) {
      int64_t i = 0, j = k;
      while (i < j) { int64_t t = d[i]; d[i] = d[j]; d[j] = t; i++; j--; }
      cnt++;
    }
    fic_drop(p);
  }
  return cnt;
}

static void fannkuch(int64_t *checksum, int64_t *maxflips) {
  int64_t n = SIZE, i, r = n, pc = 0, cs = 0, mx = 0;
  fic_ref perm1 = fic_vec_new(n, sizeof(int64_t), FIC_TAG_VEC_RAW), count = fic_vec_new(n, sizeof(int64_t), FIC_TAG_VEC_RAW);
  int64_t *p1 = (int64_t *)FIC_VEC(perm1)->data, *c = (int64_t *)FIC_VEC(count)->data;
  FIC_VEC(perm1)->len = n; FIC_VEC(count)->len = n;
  for (i = 0; i < n; i++) { p1[i] = i; c[i] = 0; }
  for (;;) {
    int64_t f;
    while (r != 1) { c[r - 1] = r; r--; }     /* setCounts */
    f = flips(perm1);
    cs += (pc % 2 == 0) ? f : -f;
    if (f > mx) mx = f;
    for (;;) {                                /* nextPerm */
      int64_t p0;
      if (r == n) goto done;
      p0 = p1[0];
      for (i = 0; i < r; i++) p1[i] = p1[i + 1];
      p1[r] = p0;
      if (--c[r] > 0) break;
      r++;
    }
    pc++;
  }
done:
  fic_drop(perm1); fic_drop(count);
  *checksum = cs; *maxflips = mx;
}

int main(int argc, char **argv) {
  int i; int64_t cs = 0, mx = 0, sink = 0; size_t allocs; clock_t strt, stop;
  if (argc > 1) SIZE = atoi(argv[1]);
  fic_total_allocs = 0;
  fannkuch(&cs, &mx);
  allocs = fic_total_allocs;
  printf("%lld\r\nPfannkuchen(%lld) = %lld\r\n", (long long)cs, (long long)SIZE, (long long)mx);
  strt = clock();
  for (i = 0; i < NUMLOOPS; i++) { int64_t a, b; fannkuch(&a, &b); sink += a + b; }
  stop = clock();
  printf("(%d runs in %ld milliseconds, check %lld; %zu allocations per run, %zu objects still live)\r\n",
         NUMLOOPS, (long)((stop - strt) * 1000L / CLOCKS_PER_SEC), (long long)sink, allocs, fic_live_objects);
  return fic_live_objects == 0 ? 0 : 1;
}
