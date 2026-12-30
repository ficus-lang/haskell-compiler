/* spectral.c -- what the Ficcus compiler should emit for Spectral.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 -ffp-contract=off spectral.c -o spectral -lm
 *
 * Vectors are RAW vectors of double. Array.initialize n (\i -> sumRow ...) fills a fresh
 * vector in place; sumRow/sumCol are loops over borrowed vectors with the bounds test
 * hoisted out. The matrix element is computed, never stored. Float output uses integer
 * arithmetic (round to 9 decimals as Elm's `round`: floor (x + 0.5)).
 */
#include <math.h>
#include <stdio.h>
#include <time.h>
#include "ficrt.h"

#ifndef NUMLOOPS
#define NUMLOOPS 3
#endif

static double *dat(fic_ref v) { return (double *)FIC_VEC(v)->data; }

static fic_ref newvec(int64_t n) {
  fic_ref v = fic_vec_new(n, sizeof(double), FIC_TAG_VEC_RAW);
  FIC_VEC(v)->len = n;
  return v;
}

static double A(int64_t i, int64_t j) { return 1.0 / (double)(((i + j) * (i + j + 1)) / 2 + i + 1); }

static fic_ref mulAv(int64_t n, fic_ref v) {            /* v borrowed */
  fic_ref r = newvec(n); const double *x = dat(v); double *o = dat(r);
  for (int64_t i = 0; i < n; i++) { double acc = 0; for (int64_t j = 0; j < n; j++) acc = acc + A(i, j) * x[j]; o[i] = acc; }
  return r;
}

static fic_ref mulAtv(int64_t n, fic_ref v) {
  fic_ref r = newvec(n); const double *x = dat(v); double *o = dat(r);
  for (int64_t i = 0; i < n; i++) { double acc = 0; for (int64_t j = 0; j < n; j++) acc = acc + A(j, i) * x[j]; o[i] = acc; }
  return r;
}

static fic_ref mulAtAv(int64_t n, fic_ref v) {
  fic_ref t = mulAv(n, v), r = mulAtv(n, t);
  fic_drop(t);
  return r;
}

static double spectralNorm(int64_t n) {
  fic_ref u = newvec(n), v = newvec(n);
  double vBv = 0, vv = 0;
  for (int64_t i = 0; i < n; i++) { dat(u)[i] = 1; dat(v)[i] = 0; }
  for (int k = 0; k < 10; k++) {
    fic_ref v2 = mulAtAv(n, u), u2;
    fic_drop(v); v = v2;
    u2 = mulAtAv(n, v);
    fic_drop(u); u = u2;
  }
  for (int64_t i = 0; i < n; i++) { vBv = vBv + dat(u)[i] * dat(v)[i]; vv = vv + dat(v)[i] * dat(v)[i]; }
  fic_drop(u); fic_drop(v);
  return sqrt(vBv / vv);
}

static void nine(double x) {
  int64_t r = (int64_t)floor(x * 1.0e9 + 0.5);
  printf("%lld.%09lld", (long long)(r / 1000000000), (long long)(r % 1000000000));
}

int main(void) {
  int i; double sink = 0; size_t allocs; clock_t strt, stop;
  fic_total_allocs = 0;
  printf("n = 100: "); nine(spectralNorm(100)); printf("\r\n");
  printf("n = 500: "); nine(spectralNorm(500)); printf("\r\n");
  allocs = fic_total_allocs;
  strt = clock();
  for (i = 0; i < NUMLOOPS; i++) sink += spectralNorm(500);
  stop = clock();
  printf("(%d runs in %ld milliseconds, check %.1f; %zu allocations per run, %zu objects still live)\r\n",
         NUMLOOPS, (long)((stop - strt) * 1000L / CLOCKS_PER_SEC), sink, allocs, fic_live_objects);
  return fic_live_objects == 0 ? 0 : 1;
}
