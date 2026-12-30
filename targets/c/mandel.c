/* mandel.c -- what the Ficcus compiler should emit for Mandelbrot.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 -ffp-contract=off mandel.c -o mandel -lm
 *
 * (-ffp-contract=off: no fused multiply-add, so every Float operation is the exactly rounded
 * IEEE operation Elm/JavaScript performs. -lm only for sqrt and floor.)
 * Tests Float records and Float printing:
 *   - Complex = { re, im } is a C struct passed and returned by value: the whole escape loop
 *     is register arithmetic after inlining, no allocation;
 *   - Stats, a record of eleven fields (88 bytes), is the accumulator of a nested Array.foldl:
 *     after inlining it lives in registers/stack and "record update" is a field assignment on
 *     the local copy; if it is NOT inlined, passing 88 bytes by value is the large-record
 *     question of the decisions file (here: by value, the compiler's choice to make);
 *   - Array (Array Int) = a REF vector of RAW vectors of int64; Array.get returns a
 *     borrowed pointer (NULL = Nothing) and `== Just maxIter` is a null test plus compare;
 *   - Bitwise.or/shiftLeftBy are plain shifts;
 *   - String.fromFloat must give exactly what JavaScript gives (shortest digits that read back
 *     to the same double, exponent form for >= 1e21 and < 1e-6): fic_float_to_string below is
 *     the simple (slow) way, a printf precision search, a real runtime needs Ryu or similar;
 *   - round is JavaScript's Math.round (ties toward +infinity), unlike C's round.
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "ficrt.h"

#define NUMLOOPS 5
static const int64_t size = 600, maxIter = 200;

typedef struct Complex { double re, im; } Complex;
static Complex mul(Complex a, Complex b) { Complex r; r.re = a.re * b.re - a.im * b.im; r.im = a.re * b.im + a.im * b.re; return r; }
static Complex add(Complex a, Complex b) { Complex r; r.re = a.re + b.re; r.im = a.im + b.im; return r; }
static double norm2(Complex z) { return z.re * z.re + z.im * z.im; }

static int64_t escape(Complex c) {
  Complex z; int64_t n = 0;
  z.re = 0.0; z.im = 0.0;
  while (!(n >= maxIter || norm2(z) > 4.0)) { z = add(mul(z, z), c); n = n + 1; }
  return n;
}
static Complex pointAt(int64_t x, int64_t y) {
  Complex p;
  p.re = 2.0 * (double)x / (double)size - 1.5;
  p.im = 2.0 * (double)y / (double)size - 1.0;
  return p;
}

/* Array (Array Int): built with Array.initialize = push in place on a unique vector */
static fic_ref makeGrid(void) {
  fic_ref g = fic_vec_new(size, sizeof(fic_ref), FIC_TAG_VEC_REF);
  int64_t x, y;
  for (y = 0; y < size; y++) {
    fic_ref row = fic_vec_new(size, sizeof(int64_t), FIC_TAG_VEC_RAW);
    for (x = 0; x < size; x++) { int64_t n = escape(pointAt(x, y)); row = fic_vec_push(row, &n); }
    g = fic_vec_push(g, &row);
  }
  return g;
}

typedef struct Stats {
  int64_t x, y, inside, total, ck;
  double minRe, maxRe, minIm, maxIm, sumRe, sumIm;
} Stats;

static double fmin_js(double a, double b) { return a < b ? a : b; }   /* Basics.min */
static double fmax_js(double a, double b) { return a > b ? a : b; }   /* Basics.max */

static Stats step(int64_t n, Stats s) {
  Stats s1 = s;
  s1.x = s.x + 1;
  s1.total = s.total + n;
  s1.ck = (s.ck + n * ((s.x * 7 + s.y * 13) % 101 + 1)) % 1000000007;
  if (n == maxIter) {
    Complex p = pointAt(s.x, s.y);
    s1.inside = s1.inside + 1;
    s1.minRe = fmin_js(s1.minRe, p.re); s1.maxRe = fmax_js(s1.maxRe, p.re);
    s1.minIm = fmin_js(s1.minIm, p.im); s1.maxIm = fmax_js(s1.maxIm, p.im);
    s1.sumRe = s1.sumRe + p.re; s1.sumIm = s1.sumIm + p.im;
  }
  return s1;
}
static Stats rowStep(fic_ref row, Stats s) {                 /* row borrowed */
  const int64_t *d = (const int64_t *)FIC_VEC(row)->data; int64_t i, len = FIC_VEC(row)->len;
  s.x = 0;
  for (i = 0; i < len; i++) s = step(d[i], s);
  s.y = s.y + 1;
  return s;
}
static Stats computeStats(fic_ref grid) {
  Stats s; int64_t y;
  s.x = 0; s.y = 0; s.inside = 0; s.total = 0; s.ck = 0;
  s.minRe = 1.0e10; s.maxRe = -1.0e10; s.minIm = 1.0e10; s.maxIm = -1.0e10; s.sumRe = 0.0; s.sumIm = 0.0;
  for (y = 0; y < FIC_VEC(grid)->len; y++) s = rowStep(((fic_ref *)FIC_VEC(grid)->data)[y], s);
  return s;
}

static int64_t packByte(fic_ref row, int64_t b) {
  int64_t acc = 0, i;
  for (i = 0; i <= 7; i++) {
    const int64_t *p = (const int64_t *)fic_vec_get(row, b * 8 + i);       /* Array.get ... == Just maxIter */
    acc = (acc << 1) | ((p != NULL && *p == maxIter) ? 1 : 0);
  }
  return acc;
}
static int64_t bitmapHash(fic_ref grid) {
  int64_t h = 7, y, b;
  for (y = 0; y < FIC_VEC(grid)->len; y++) {
    fic_ref row = ((fic_ref *)FIC_VEC(grid)->data)[y];
    for (b = 0; b <= size / 8 - 1; b++) h = (h * 257 + packByte(row, b)) % 1000000007;
  }
  return h;
}

/* ---- String.fromFloat as JavaScript prints a Number ---------------------------------------- */
static void fic_float_to_string(double v, char *out) {      /* out: at least 40 bytes */
  char buf[48], digits[24]; int p, k = 0, n, e10, i;
  const char *q; size_t o = 0;
  if (v != v) { strcpy(out, "NaN"); return; }
  if (v == 0.0) { strcpy(out, "0"); return; }                 /* also -0 */
  if (v < 0) { out[o++] = '-'; v = -v; }
  if (v > 1.7976931348623157e308) { strcpy(out + o, "Infinity"); return; }
  for (p = 0; p <= 16; p++) { snprintf(buf, sizeof buf, "%.*e", p, v); if (strtod(buf, NULL) == v) break; }
  for (q = buf; *q != 'e'; q++) if (*q != '.') digits[k++] = *q;
  e10 = atoi(q + 1);
  while (k > 1 && digits[k - 1] == '0') k--;
  n = e10 + 1;                                                /* value = 0.digits * 10^n */
  if (k <= n && n <= 21) {
    memcpy(out + o, digits, (size_t)k); o += (size_t)k;
    for (i = 0; i < n - k; i++) out[o++] = '0';
  } else if (0 < n && n <= 21) {
    memcpy(out + o, digits, (size_t)n); o += (size_t)n; out[o++] = '.';
    memcpy(out + o, digits + n, (size_t)(k - n)); o += (size_t)(k - n);
  } else if (-6 < n && n <= 0) {
    out[o++] = '0'; out[o++] = '.';
    for (i = 0; i < -n; i++) out[o++] = '0';
    memcpy(out + o, digits, (size_t)k); o += (size_t)k;
  } else {
    int e = n - 1;
    out[o++] = digits[0];
    if (k > 1) { out[o++] = '.'; memcpy(out + o, digits + 1, (size_t)(k - 1)); o += (size_t)(k - 1); }
    o += (size_t)sprintf(out + o, "e%c%d", e < 0 ? '-' : '+', e < 0 ? -e : e);
  }
  out[o] = 0;
}
static int64_t js_round(double x) {                          /* Math.round: ties toward +infinity */
  double f = floor(x);
  return (int64_t)(x - f >= 0.5 ? f + 1.0 : f);
}

static void printF(const char *label, double v) { char b[48]; fic_float_to_string(v, b); printf("%s%s", label, b); }

static int64_t run(int verbose) {
  fic_ref grid = makeGrid();
  Stats st = computeStats(grid);
  int64_t hash = bitmapHash(grid);
  if (verbose) {
    static const char palette[] = " .:-=+*#%@";
    double total = (double)(size * size), inside = (double)st.inside;
    volatile double zero = 0.0;
    double floats[] = { 0.1 + 0.2, 1.0 / 3.0, 2.0 / 3.0, 100.0, 1.0e21, 1.0e-7, 123456789.125, 1.5e300, 5.0e-324,
                        1.7976931348623157e308, -2.5, 0.0 / zero, 1.0 / zero, -1.0 / zero, 4.35, 0.000001, 1.0e20,
                        1.2345678901234567e19, sqrt(2.0), 9007199254740992.0, 0.5e-6, -zero, 1.0e-6, 1.2345678901234568e20,
                        1.0e22, 0.1, 4.9406564584124654e-324, 2.2250738585072014e-308 };
    static const double rounds[] = { -2.5, -1.5, -0.5, 0.5, 1.5, 2.5, 0.49999999999999994, 2.4999999999999996 };
    size_t i; int64_t x, y;
    printf("grid: %lld x %lld, max %lld iterations\r\n", (long long)size, (long long)size, (long long)maxIter);
    printf("inside: %lld\r\ntotal iterations: %lld\r\ncount checksum: %lld\r\nbitmap hash: %lld\r\n",
           (long long)st.inside, (long long)st.total, (long long)st.ck, (long long)hash);
    for (y = 0; y <= 23; y++) {
      char line[61];
      for (x = 0; x <= 59; x++) {
        const fic_ref *r = (const fic_ref *)fic_vec_get(grid, y * 25 + 12);      /* Array.get |> andThen Array.get */
        const int64_t *c = r != NULL ? (const int64_t *)fic_vec_get(*r, x * 10 + 5) : NULL;
        int64_t n = c != NULL ? *c : 0, idx = n >= maxIter ? 9 : (n / 3 < 8 ? n / 3 : 8);
        line[x] = palette[idx];
      }
      line[60] = 0; printf("%s\r\n", line);
    }
    printF("area estimate: ", 4.0 * inside / total); printf("\r\n");
    printF("mean iterations: ", (double)st.total / total); printf("\r\n");
    printF("re range of inside points: ", st.minRe); printF(" to ", st.maxRe); printf("\r\n");
    printF("im range of inside points: ", st.minIm); printF(" to ", st.maxIm); printf("\r\n");
    printF("centroid: ", st.sumRe / inside); printF(", ", st.sumIm / inside); printf("\r\n");
    printf("floats:");
    for (i = 0; i < sizeof floats / sizeof floats[0]; i++) printF(" ", floats[i]);
    printf("\r\nisNaN: %s, isInfinite: %s\r\n", (0.0 / zero) != (0.0 / zero) ? "yes" : "no", isinf(1.0 / zero) ? "yes" : "no");
    printf("round:");
    for (i = 0; i < sizeof rounds / sizeof rounds[0]; i++) printf(" %lld", (long long)js_round(rounds[i]));
    printf("\r\nfloor ceiling truncate: %lld %lld %lld %lld %lld %lld %lld %lld %lld\r\n",
           (long long)floor(-1.5), (long long)ceil(-1.5), (long long)(-1.5), (long long)floor(1.5), (long long)ceil(1.5),
           (long long)(1.9), (long long)(-1.9), (long long)floor(3.0), (long long)ceil(3.0));
  }
  fic_drop(grid);
  return st.ck + hash + st.inside;
}

int main(void) {
  int i; int64_t sink = 0; size_t allocs; clock_t strt, stop;
  fic_total_allocs = 0;
  run(1);
  allocs = fic_total_allocs;
  strt = clock();
  for (i = 0; i < NUMLOOPS; i++) sink += run(0);
  stop = clock();
  printf("(%d runs in %ld milliseconds, check %lld; %zu allocations per run, %zu objects still live)\r\n", NUMLOOPS,
         (long)((stop - strt) * 1000L / CLOCKS_PER_SEC), (long long)sink, allocs, fic_live_objects);
  return fic_live_objects == 0 ? 0 : 1;
}
