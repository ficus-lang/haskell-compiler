/* nbody.c -- what the Ficcus compiler should emit for NBody.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 -ffp-contract=off nbody.c -o nbody -lm
 *
 * Body = { x, y, z, vx, vy, vz, mass } is a C struct of seven doubles (56 bytes, no
 * references), so `Array Body` is a RAW vector with a 56 byte element and a compiler can
 * keep it in the vector without any per-element reference counting:
 *   - Array.get i = a borrowed pointer into the vector (NULL = Nothing); the Elm
 *     `case (Array.get i, Array.get j) of (Just bi, Just bj)` is two null tests; the record
 *     update `{ bi | vx = ... }` copies the 56 bytes, changes three fields and
 *     Array.set stores it back; the vector is unique, so the set is in place (fic_vec_set);
 *   - Array.map move on a unique vector is an in place loop (drop-reuse of the vector: the
 *     result takes the memory of the argument);
 *   - the constant list `pairs` is a static table of index pairs;
 *   - the loop `run` is a self tail call, so a plain loop.
 * The one allocation per run is the vector itself. Floats: only + - * / and sqrt, built
 * with -ffp-contract=off so the results equal JavaScript's bit for bit.
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "ficrt.h"

#ifndef STEPS
#define STEPS 1000000
#endif
static const int64_t steps = STEPS;
static const double dt = 0.01, pi = 3.141592653589793, daysPerYear = 365.24;

typedef struct Body { double x, y, z, vx, vy, vz, mass; } Body;

static const int pairs[10][2] = { {0,1}, {0,2}, {0,3}, {0,4}, {1,2}, {1,3}, {1,4}, {2,3}, {2,4}, {3,4} };

static fic_ref initialBodies(void) {
  const double solarMass = 4 * pi * pi;
  Body b[5];
  fic_ref v = fic_vec_new(5, sizeof(Body), FIC_TAG_VEC_RAW);
  int i;
  b[0].x = 0; b[0].y = 0; b[0].z = 0; b[0].vx = 0; b[0].vy = 0; b[0].vz = 0; b[0].mass = solarMass;
  b[1].x = 4.8414314424647209e0; b[1].y = -1.16032004402742839e0; b[1].z = -1.03622044471123109e-1;
  b[1].vx = 1.66007664274403694e-3 * daysPerYear; b[1].vy = 7.69901118419740425e-3 * daysPerYear;
  b[1].vz = -6.90460016972063023e-5 * daysPerYear; b[1].mass = 9.54791938424326609e-4 * solarMass;
  b[2].x = 8.34336671824457987e0; b[2].y = 4.12479856412430479e0; b[2].z = -4.03523417114321381e-1;
  b[2].vx = -2.76742510726862411e-3 * daysPerYear; b[2].vy = 4.99852801234917238e-3 * daysPerYear;
  b[2].vz = 2.30417297573763929e-5 * daysPerYear; b[2].mass = 2.85885980666130812e-4 * solarMass;
  b[3].x = 1.28943695621391310e1; b[3].y = -1.51111514016986312e1; b[3].z = -2.23307578892655734e-1;
  b[3].vx = 2.96460137564761618e-3 * daysPerYear; b[3].vy = 2.37847173959480950e-3 * daysPerYear;
  b[3].vz = -2.96589568540237556e-5 * daysPerYear; b[3].mass = 4.36624404335156298e-5 * solarMass;
  b[4].x = 1.53796971148509165e1; b[4].y = -2.59193146099879641e1; b[4].z = 1.79258772950371181e-1;
  b[4].vx = 2.68067772490389322e-3 * daysPerYear; b[4].vy = 1.62824170038242295e-3 * daysPerYear;
  b[4].vz = -9.51592254519715870e-5 * daysPerYear; b[4].mass = 5.15138902046611451e-5 * solarMass;
  for (i = 0; i < 5; i++) v = fic_vec_push(v, &b[i]);
  return v;
}

static fic_ref offsetMomentum(fic_ref bodies) {              /* consumes, returns the updated vector */
  const double solarMass = 4 * pi * pi;
  double mx = 0.0, my = 0.0, mz = 0.0; int64_t i;
  const Body *sun;
  for (i = 0; i < FIC_VEC(bodies)->len; i++) {                /* Array.foldl add (0,0,0) */
    const Body *b = (const Body *)fic_vec_get(bodies, i);
    mx = mx + b->vx * b->mass; my = my + b->vy * b->mass; mz = mz + b->vz * b->mass;
  }
  sun = (const Body *)fic_vec_get(bodies, 0);
  if (sun != NULL) {
    Body s = *sun;
    s.vx = -mx / solarMass; s.vy = -my / solarMass; s.vz = -mz / solarMass;
    return fic_vec_set(bodies, 0, &s);
  }
  return bodies;
}

static fic_ref interact(int i, int j, fic_ref bodies) {      /* bodies consumed */
  const Body *pi_ = (const Body *)fic_vec_get(bodies, i), *pj = (const Body *)fic_vec_get(bodies, j);
  if (pi_ != NULL && pj != NULL) {
    Body bi = *pi_, bj = *pj;                                 /* the Just payloads, copied out */
    double dx = bi.x - bj.x, dy = bi.y - bj.y, dz = bi.z - bj.z;
    double d2 = dx * dx + dy * dy + dz * dz;
    double mag = dt / (d2 * sqrt(d2));
    Body ni = bi, nj = bj;
    ni.vx = bi.vx - dx * bj.mass * mag; ni.vy = bi.vy - dy * bj.mass * mag; ni.vz = bi.vz - dz * bj.mass * mag;
    nj.vx = bj.vx + dx * bi.mass * mag; nj.vy = bj.vy + dy * bi.mass * mag; nj.vz = bj.vz + dz * bi.mass * mag;
    bodies = fic_vec_set(bodies, i, &ni);
    bodies = fic_vec_set(bodies, j, &nj);
  }
  return bodies;
}

static Body move(Body b) {
  b.x = b.x + dt * b.vx; b.y = b.y + dt * b.vy; b.z = b.z + dt * b.vz;
  return b;
}
static fic_ref advance(fic_ref bodies) {                     /* consumes */
  int k; int64_t i;
  for (k = 0; k < 10; k++) bodies = interact(pairs[k][0], pairs[k][1], bodies);
  bodies = fic_vec_unique(bodies);                            /* Array.map: in place when unique */
  for (i = 0; i < FIC_VEC(bodies)->len; i++) {
    Body *b = (Body *)fic_vec_at(bodies, i);
    *b = move(*b);
  }
  return bodies;
}

static double energy(fic_ref bodies) {                        /* borrowed */
  double e = 0.0; int64_t i; int k;
  for (i = 0; i < FIC_VEC(bodies)->len; i++) {
    const Body *b = (const Body *)fic_vec_get(bodies, i);
    e = e + 0.5 * b->mass * (b->vx * b->vx + b->vy * b->vy + b->vz * b->vz);
  }
  for (k = 0; k < 10; k++) {
    const Body *bi = (const Body *)fic_vec_get(bodies, pairs[k][0]), *bj = (const Body *)fic_vec_get(bodies, pairs[k][1]);
    if (bi != NULL && bj != NULL) {
      double dx = bi->x - bj->x, dy = bi->y - bj->y, dz = bi->z - bj->z;
      e = e - (bi->mass * bj->mass) / sqrt(dx * dx + dy * dy + dz * dz);
    }
  }
  return e;
}

static void fic_float_to_string(double v, char *out) {        /* JavaScript's Number toString, see mandel.c */
  char buf[48], digits[24]; int p, k = 0, n, e10, i;
  const char *q; size_t o = 0;
  if (v != v) { strcpy(out, "NaN"); return; }
  if (v == 0.0) { strcpy(out, "0"); return; }
  if (v < 0) { out[o++] = '-'; v = -v; }
  if (v > 1.7976931348623157e308) { strcpy(out + o, "Infinity"); return; }
  for (p = 0; p <= 16; p++) { snprintf(buf, sizeof buf, "%.*e", p, v); if (strtod(buf, NULL) == v) break; }
  for (q = buf; *q != 'e'; q++) if (*q != '.') digits[k++] = *q;
  e10 = atoi(q + 1);
  while (k > 1 && digits[k - 1] == '0') k--;
  n = e10 + 1;
  if (k <= n && n <= 21) { memcpy(out + o, digits, (size_t)k); o += (size_t)k; for (i = 0; i < n - k; i++) out[o++] = '0'; }
  else if (0 < n && n <= 21) { memcpy(out + o, digits, (size_t)n); o += (size_t)n; out[o++] = '.'; memcpy(out + o, digits + n, (size_t)(k - n)); o += (size_t)(k - n); }
  else if (-6 < n && n <= 0) { out[o++] = '0'; out[o++] = '.'; for (i = 0; i < -n; i++) out[o++] = '0'; memcpy(out + o, digits, (size_t)k); o += (size_t)k; }
  else { int e = n - 1; out[o++] = digits[0]; if (k > 1) { out[o++] = '.'; memcpy(out + o, digits + 1, (size_t)(k - 1)); o += (size_t)(k - 1); } o += (size_t)sprintf(out + o, "e%c%d", e < 0 ? '-' : '+', e < 0 ? -e : e); }
  out[o] = 0;
}
static void printF(const char *label, double v) { char b[48]; fic_float_to_string(v, b); printf("%s%s", label, b); }
static void bodyLine(const char *name, int i, fic_ref bodies) {
  const Body *b = (const Body *)fic_vec_get(bodies, i);
  if (b == NULL) { printf("%s: missing\r\n", name); return; }
  printf("%s:", name);
  printF(" ", b->x); printF(" ", b->y); printF(" ", b->z); printF(" ", b->vx); printF(" ", b->vy); printF(" ", b->vz);
  printf("\r\n");
}

static fic_ref run(int64_t n, fic_ref bodies) {              /* consumes; self tail call = loop */
  while (n > 0) { bodies = advance(bodies); n--; }
  return bodies;
}

static double once(int verbose) {
  fic_ref start = offsetMomentum(initialBodies()), after1000, final;
  double e0 = energy(start), e1000, efinal;
  fic_dup(start);                                             /* start is used twice more: the first run copies on its first set */
  after1000 = run(1000, start);
  e1000 = energy(after1000);
  final = run(steps, start);                                  /* last use of start: unique again, updated in place */
  efinal = energy(final);
  if (verbose) {
    printf("bodies: %lld\r\n", (long long)FIC_VEC(final)->len);
    printF("energy at start: ", e0); printf("\r\n");
    printF("energy after 1000 steps: ", e1000); printf("\r\n");
    printf("energy after %lld steps: ", (long long)steps); printF("", efinal); printf("\r\n");
    bodyLine("sun", 0, final); bodyLine("jupiter", 1, final); bodyLine("neptune", 4, final);
  }
  fic_drop(after1000); fic_drop(final);
  return efinal;
}

int main(void) {
  const int NUMLOOPS = 5;
  int i; double sink = 0.0; size_t allocs; clock_t strt, stop;
  fic_total_allocs = 0;
  once(1);
  allocs = fic_total_allocs;
  strt = clock();
  for (i = 0; i < NUMLOOPS; i++) sink += once(0);
  stop = clock();
  printf("(%d runs in %ld milliseconds, check ", NUMLOOPS, (long)((stop - strt) * 1000L / CLOCKS_PER_SEC));
  printF("", sink);
  printf("; %zu allocations per run, %zu objects still live)\r\n", allocs, fic_live_objects);
  return fic_live_objects == 0 ? 0 : 1;
}
