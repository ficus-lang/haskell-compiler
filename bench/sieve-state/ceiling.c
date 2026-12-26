/* ceiling.c -- SIEVE-STATE (docs/notes/SIEVE-STATE.md): the page sieve of bench/gourdon written in C, as a
   ceiling for what the Firmiana source could reach. Same wheel (one byte per 30 numbers, bit k for residue
   R[k], a SET bit is composite) and same count. Every step of the note is a run time switch:

     ceiling [-k 0|1] [-s 0|1] [-g PAGE] [-c CHUNK] [-S SMALL] [-P PATMAX] [-t THREADS] LIMIT

     -k 0  cull each prime in 8 strided passes, one bit per write into 64 bit words (as the Firmiana code does)
     -k 1  one pass, 8 culls per wheel turn, byte writes, literal masks: 8 kernels by p mod 30, each entered
           at any of the 8 wheel positions (the "64 kernels")
     -s 0  each prime's first multiple worked out again (a division) for every page or chunk
     -s 1  each prime's next multiple and wheel position kept between pages and chunks
     -g    page size in bytes (default 524288); the medium primes are culled over a whole page
     -c    chunk size in bytes for the small primes (0: no chunks, every prime over the whole page)
     -S    the small primes are those below this (default: the chunk size)
     -P    largest pre-culled prime: 17 (one pattern, as before PRIME-ALG), 31, 43, 59, 71, 83 (six), ...
     -t    threads (default 1)
     -a 1  aligned tiers: the small and medium primes are kept at the start of a wheel turn and grouped by
           p mod 30, so a kernel crosses whole turns with literal masks and no entry switch; a last turn that
           runs past the chunk or page writes into an overflow area that is ORed into the next page

   Build as `fmn make` builds a program: gcc -std=c99 -O2 -ffp-contract=off, plus -mpopcnt.
   Written for SIEVE-STATE; primesieve's method (EratSmall's per prime state and wheel switch, L1 sized
   chunks for small primes, grouped pre-sieve patterns) was read for understanding, no code is taken. */
#define _POSIX_C_SOURCE 200809L
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const int R[8] = {1, 7, 11, 13, 17, 19, 23, 29};
static int POS30[30];

/* ---- options ---- */
static int optK = 1, optS = 1, optT = 1, optX = 0, optA = 0;   /* -x 1 skips the medium tier, 2 the small: timing only */
static int64_t optG = 524288, optC = 0, optSmall = -1, optP = 83;
static uint64_t X;

/* ---- the 64 kernels ---- */
#define RR(j) ((j) == 0 ? 1 : (j) == 1 ? 7 : (j) == 2 ? 11 : (j) == 3 ? 13 : (j) == 4 ? 17 : (j) == 5 ? 19 : (j) == 6 ? 23 : 29)
#define PS(v) ((v) == 1 ? 0 : (v) == 7 ? 1 : (v) == 11 ? 2 : (v) == 13 ? 3 : (v) == 17 ? 4 : (v) == 19 ? 5 : (v) == 23 ? 6 : 7)
#define CC(ri, j) ((RR(ri) * RR(j)) / 30)                         /* byte carry of r * R[j] */
#define MM(ri, j) ((uint8_t)(1u << PS((RR(ri) * RR(j)) % 30)))   /* the bit of r * R[j] */
#define OFF(ri, j) ((int64_t)q * RR(j) + CC(ri, j))               /* byte of p * (30k + R[j]) - p * k */

/* cull from byte *pi (relative to s), at wheel position *pj, up to byte end; on return *pi is relative to end */
#define KERNEL(ri)                                                                                          \
  static void cull_##ri(uint8_t *s, int64_t end, int64_t p, int64_t q, int64_t *pi, uint8_t *pj) {          \
    const int64_t o0 = OFF(ri, 0), o1 = OFF(ri, 1), o2 = OFF(ri, 2), o3 = OFF(ri, 3), o4 = OFF(ri, 4),     \
                  o5 = OFF(ri, 5), o6 = OFF(ri, 6), o7 = OFF(ri, 7);                                        \
    int64_t i = *pi;                                                                                        \
    int j = *pj;                                                                                            \
    switch (j) {                                                                                            \
      for (;;) {                                                                                            \
      case 0: {                                                                                             \
        int64_t b = i - o0;                                                                                 \
        for (; b + o7 < end; b += p) {                                                                      \
          s[b + o0] |= MM(ri, 0); s[b + o1] |= MM(ri, 1); s[b + o2] |= MM(ri, 2); s[b + o3] |= MM(ri, 3);   \
          s[b + o4] |= MM(ri, 4); s[b + o5] |= MM(ri, 5); s[b + o6] |= MM(ri, 6); s[b + o7] |= MM(ri, 7);   \
        }                                                                                                   \
        i = b + o0;                                                                                         \
        if (i >= end) { j = 0; break; } s[i] |= MM(ri, 0); i += o1 - o0;                                    \
      }                                                                                                     \
      /* fall through */                                                                                    \
      case 1: if (i >= end) { j = 1; break; } s[i] |= MM(ri, 1); i += o2 - o1; /* fall through */          \
      case 2: if (i >= end) { j = 2; break; } s[i] |= MM(ri, 2); i += o3 - o2; /* fall through */          \
      case 3: if (i >= end) { j = 3; break; } s[i] |= MM(ri, 3); i += o4 - o3; /* fall through */          \
      case 4: if (i >= end) { j = 4; break; } s[i] |= MM(ri, 4); i += o5 - o4; /* fall through */          \
      case 5: if (i >= end) { j = 5; break; } s[i] |= MM(ri, 5); i += o6 - o5; /* fall through */          \
      case 6: if (i >= end) { j = 6; break; } s[i] |= MM(ri, 6); i += o7 - o6; /* fall through */          \
      case 7: if (i >= end) { j = 7; break; } s[i] |= MM(ri, 7); i += p + o0 - o7;                         \
      }                                                                                                     \
    }                                                                                                       \
    *pi = i - end;                                                                                          \
    *pj = (uint8_t)j;                                                                                       \
  }
KERNEL(0) KERNEL(1) KERNEL(2) KERNEL(3) KERNEL(4) KERNEL(5) KERNEL(6) KERNEL(7)

/* the same multiples, in 8 strided passes of one bit per write into words (the Firmiana code's way) */
static void cull_planes(uint64_t *w, int64_t end, int64_t p, int64_t q, int ri, int64_t *pi, uint8_t *pj) {
  int64_t off[8], next = INT64_MAX;
  int nj = 0;
  for (int j = 0; j < 8; j++) off[j] = q * R[j] + (R[ri] * R[j]) / 30;
  int64_t base = *pi - off[*pj];                       /* the byte p * k of the current wheel turn */
  for (int j = 0; j < 8; j++) {
    int64_t b = base + off[j] + (j < *pj ? p : 0);
    uint64_t bit = (uint64_t)POS30[(R[ri] * R[j]) % 30];
    for (; b < end; b += p) w[b >> 3] |= (uint64_t)1 << (8 * (b & 7) + bit);
    if (b < next) { next = b; nj = j; }
  }
  *pi = next - end;
  *pj = (uint8_t)nj;
}

/* ---- primes ---- */
typedef struct { int64_t p, q; int ri; } Prime;
static Prime *primes;
static int nprimes, nsmall;

/* the first multiple p * m (m coprime to 30, p * m >= p * p) at or above byte `start`: byte relative to start */
static void first_multiple(const Prime *pr, uint64_t start, int64_t *pi, uint8_t *pj) {
  uint64_t p = (uint64_t)pr->p, v0 = 30 * start, m;
  if (v0 < p * p) v0 = p * p;
  m = (v0 + p - 1) / p;
  uint64_t m30 = m / 30, mr = m % 30;
  int j = 0;
  while (j < 8 && (uint64_t)R[j] < mr) j++;
  if (j == 8) { j = 0; m30++; }
  *pi = (int64_t)(p * m30 + (uint64_t)pr->q * R[j] + (uint64_t)(R[pr->ri] * R[j]) / 30 - start);
  *pj = (uint8_t)j;
}

#ifdef SPLIT_PROFILE      /* a profiling build: the two tiers as functions of their own */
#define NOINLINE __attribute__((noinline))
#define ALWAYS __attribute__((always_inline)) inline
#else
#define NOINLINE
#define ALWAYS
#endif
static ALWAYS void cull(uint8_t *s, int64_t end, const Prime *pr, int64_t *pi, uint8_t *pj) {
  if (!optK) { cull_planes((uint64_t *)s, end, pr->p, pr->q, pr->ri, pi, pj); return; }
  switch (pr->ri) {
    case 0: cull_0(s, end, pr->p, pr->q, pi, pj); break;
    case 1: cull_1(s, end, pr->p, pr->q, pi, pj); break;
    case 2: cull_2(s, end, pr->p, pr->q, pi, pj); break;
    case 3: cull_3(s, end, pr->p, pr->q, pi, pj); break;
    case 4: cull_4(s, end, pr->p, pr->q, pi, pj); break;
    case 5: cull_5(s, end, pr->p, pr->q, pi, pj); break;
    case 6: cull_6(s, end, pr->p, pr->q, pi, pj); break;
    default: cull_7(s, end, pr->p, pr->q, pi, pj); break;
  }
}

static NOINLINE void cull_small(uint8_t *s, int64_t end, const Prime *pr, int64_t *pi, uint8_t *pj) {
  cull(s, end, pr, pi, pj);
}
static NOINLINE void cull_medium(uint8_t *s, int64_t end, const Prime *pr, int64_t *pi, uint8_t *pj) {
  cull(s, end, pr, pi, pj);
}

/* ---- the pre-cull patterns: groups whose product (the period in bytes) stays small ---- */
static const int GROUPS[][5] = {
  {7, 11, 13, 17, 0}, {19, 23, 29, 31, 0}, {37, 41, 43, 0, 0}, {47, 53, 59, 0, 0}, {61, 67, 71, 0, 0},
  {73, 79, 83, 0, 0}, {89, 97, 101, 0, 0}, {103, 107, 109, 0, 0}, {113, 127, 131, 0, 0},
  {137, 139, 149, 0, 0}, {151, 157, 163, 0, 0}};
#define NGROUPS ((int)(sizeof GROUPS / sizeof GROUPS[0]))
static int ngroups, maxPre;
static uint8_t *pat[NGROUPS];
static int64_t period[NGROUPS];

static void make_patterns(int64_t longest) {
  ngroups = 0; maxPre = 0;
  for (int g = 0; g < NGROUPS && GROUPS[g][0] <= optP; g++) {
    int64_t per = 1;
    for (int k = 0; GROUPS[g][k]; k++) per *= GROUPS[g][k];
    int64_t len = per + longest + 8;
    period[g] = per;
    pat[g] = calloc((size_t)len, 1);
    for (int k = 0; GROUPS[g][k]; k++) {
      Prime pr = {GROUPS[g][k], GROUPS[g][k] / 30, POS30[GROUPS[g][k] % 30]};
      int64_t i = pr.q;                                  /* the prime itself: cofactor 1, position 0 */
      uint8_t j = 0;
      int keep = optK; optK = 1; cull(pat[g], len, &pr, &i, &j); optK = keep;
      if (GROUPS[g][k] > maxPre) maxPre = GROUPS[g][k];
    }
    ngroups++;
  }
}

/* OR up to six pattern streams into dst in one pass, in blocks of 64 bytes whose fixed trip count lets gcc
   vectorize the block at -O2 (n is a multiple of 64; with `with` set, dst's own bytes are ORed in too) */
#define BLOCKS(EXPR)                                                                                        \
  for (int64_t k = 0; k < n; k += 64)                                                                       \
    for (int m = 0; m < 64; m++) dst[k + m] = (uint8_t)(EXPR);
static void or_streams(uint8_t *restrict dst, const uint8_t *const *src, int count, int with, int64_t n) {
  const uint8_t *restrict a = src[0], *restrict b = count > 1 ? src[1] : 0, *restrict c = count > 2 ? src[2] : 0,
                *restrict d = count > 3 ? src[3] : 0, *restrict e = count > 4 ? src[4] : 0,
                *restrict f = count > 5 ? src[5] : 0;
  if (with) {
    switch (count) {
      case 1: BLOCKS(dst[k + m] | a[k + m]) break;
      case 2: BLOCKS(dst[k + m] | a[k + m] | b[k + m]) break;
      case 3: BLOCKS(dst[k + m] | a[k + m] | b[k + m] | c[k + m]) break;
      case 4: BLOCKS(dst[k + m] | a[k + m] | b[k + m] | c[k + m] | d[k + m]) break;
      case 5: BLOCKS(dst[k + m] | a[k + m] | b[k + m] | c[k + m] | d[k + m] | e[k + m]) break;
      default: BLOCKS(dst[k + m] | a[k + m] | b[k + m] | c[k + m] | d[k + m] | e[k + m] | f[k + m]) break;
    }
  } else {
    switch (count) {
      case 1: memcpy(dst, a, (size_t)n); break;
      case 2: BLOCKS(a[k + m] | b[k + m]) break;
      case 3: BLOCKS(a[k + m] | b[k + m] | c[k + m]) break;
      case 4: BLOCKS(a[k + m] | b[k + m] | c[k + m] | d[k + m]) break;
      case 5: BLOCKS(a[k + m] | b[k + m] | c[k + m] | d[k + m] | e[k + m]) break;
      default: BLOCKS(a[k + m] | b[k + m] | c[k + m] | d[k + m] | e[k + m] | f[k + m]) break;
    }
  }
}

static void fill(uint8_t *s, uint64_t start, int64_t n) {
  const uint8_t *src[NGROUPS];
  for (int g = 0; g < ngroups; g++) src[g] = pat[g] + start % (uint64_t)period[g];
  for (int g = 0; g < ngroups; g += 6) {
    int count = ngroups - g < 6 ? ngroups - g : 6;
    or_streams(s, src + g, count, g > 0, n);
  }
}

/* ---- a task: pages first to last (inclusive), with its own buffer and state ---- */
static uint64_t nbytes;                     /* bytes of the whole sieve: byte index of X, plus one */
static int64_t npages, taskPages;
static int64_t nextTask;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static uint64_t count_page(uint8_t *s, uint64_t start, int64_t n) {
  if (start + (uint64_t)n > nbytes) {                    /* the last page: past X is composite */
    int64_t keep = (int64_t)(nbytes - start);
    uint64_t lastByte = nbytes - 1;
    for (int k = 0; k < 8; k++)
      if (30 * lastByte + (uint64_t)R[k] > X) s[keep - 1] |= (uint8_t)(1u << k);
    memset(s + keep, 0xFF, (size_t)(n - keep));
  } else if (30 * (start + (uint64_t)n - 1) + 29 > X) {
    uint64_t lastByte = nbytes - 1;
    for (int k = 0; k < 8; k++)
      if (30 * lastByte + (uint64_t)R[k] > X) s[lastByte - start] |= (uint8_t)(1u << k);
  }
  uint64_t c = 0;
  for (int64_t k = 0; k < n; k += 8) {
    uint64_t w;
    memcpy(&w, s + k, 8);
    c += (uint64_t)__builtin_popcountll(~w);
  }
  return c;
}

/* ---- aligned tiers (-a 1) ---- */
typedef struct { int64_t p, q, t; } AP;        /* t: the byte p * k of the next wheel turn, relative to the segment */
typedef struct { AP *a[8]; int n[8]; } Tier;
static Tier tierSmall, tierMedium;
static Prime *large; static int nlarge;        /* primes of at least a page: the switch kernel, no overflow */

#define AKERNEL(ri)                                                                                         \
  static int64_t across_##ri(uint8_t *s, int64_t end, AP *a, int n) {                                       \
    int64_t ext = 0;                                                                                        \
    for (int k = 0; k < n; k++) {                                                                           \
      const int64_t p = a[k].p, q = a[k].q;                                                                 \
      const int64_t o0 = OFF(ri, 0), o1 = OFF(ri, 1), o2 = OFF(ri, 2), o3 = OFF(ri, 3), o4 = OFF(ri, 4),   \
                    o5 = OFF(ri, 5), o6 = OFF(ri, 6), o7 = OFF(ri, 7);                                      \
      int64_t t = a[k].t;                                                                                   \
      if (t >= end) { a[k].t = t - end; continue; }                                                         \
      for (; t < end; t += p) {                                                                             \
        s[t + o0] |= MM(ri, 0); s[t + o1] |= MM(ri, 1); s[t + o2] |= MM(ri, 2); s[t + o3] |= MM(ri, 3);     \
        s[t + o4] |= MM(ri, 4); s[t + o5] |= MM(ri, 5); s[t + o6] |= MM(ri, 6); s[t + o7] |= MM(ri, 7);     \
      }                                                                                                     \
      if (t - end > ext) ext = t - end;                                                                     \
      a[k].t = t - end;                                                                                     \
    }                                                                                                       \
    return ext;                                                                                             \
  }
AKERNEL(0) AKERNEL(1) AKERNEL(2) AKERNEL(3) AKERNEL(4) AKERNEL(5) AKERNEL(6) AKERNEL(7)

static int64_t across(int ri, uint8_t *s, int64_t end, AP *a, int n) {
  switch (ri) {
    case 0: return across_0(s, end, a, n); case 1: return across_1(s, end, a, n);
    case 2: return across_2(s, end, a, n); case 3: return across_3(s, end, a, n);
    case 4: return across_4(s, end, a, n); case 5: return across_5(s, end, a, n);
    case 6: return across_6(s, end, a, n); default: return across_7(s, end, a, n);
  }
}

static void add_to(Tier *t, const Prime *pr) {
  int r = pr->ri;
  t->a[r] = realloc(t->a[r], sizeof(AP) * (size_t)(t->n[r] + 1));
  t->a[r][t->n[r]].p = pr->p; t->a[r][t->n[r]].q = pr->q; t->a[r][t->n[r]].t = 0;
  t->n[r]++;
}

/* make a prime active at segment start `start`: cross off the rest of the turn of its first multiple (which may
   reach into the overflow area) and keep the start of the next turn */
static void align(uint8_t *s, uint64_t start, AP *ap, int ri) {
  Prime pr = {ap->p, ap->q, ri};
  int64_t i; uint8_t j;
  first_multiple(&pr, start, &i, &j);
  int64_t base = i - (ap->q * R[j] + (R[ri] * R[j]) / 30);
  for (int k = j; k < 8; k++)
    s[base + ap->q * R[k] + (R[ri] * R[k]) / 30] |= (uint8_t)(1u << POS30[(R[ri] * R[k]) % 30]);
  ap->t = base + ap->p;
}

/* activate the primes of a tier whose square is below `top`, then cross off the segment; returns the overflow */
static int64_t tier_segment(Tier *t, int *act, uint8_t *s, uint64_t start, int64_t end, AP **work) {
  int64_t ext = 0;
  uint64_t top = 30 * (start + (uint64_t)end);
  for (int r = 0; r < 8; r++) {
    AP *a = work[r];
    while (act[r] < t->n[r] && (uint64_t)(a[act[r]].p * a[act[r]].p) < top) {
      align(s, start, &a[act[r]], r);
      if (a[act[r]].t - end > ext) ext = a[act[r]].t - end;     /* align may write past the end too */
      act[r]++;
    }
    int64_t e = across(r, s, end, a, act[r]);
    if (e > ext) ext = e;
  }
  return ext;
}

static void fill_chunk(uint8_t *s, uint8_t *over, uint64_t start, int64_t c, int64_t chunk, int64_t carry) {
  fill(s + c, start + (uint64_t)c, chunk);
  if (c < carry) {
    int64_t n = carry - c < chunk ? carry - c : chunk;
    for (int64_t k = 0; k < n; k++) s[c + k] |= over[c + k];
    memset(over + c, 0, (size_t)n);
  }
}

static uint64_t run_task_aligned(int64_t first, int64_t last, uint8_t *s, int64_t *idx, uint8_t *pos,
                                 AP **ws, AP **wm) {
  uint64_t total = 0;
  int64_t chunk = optC > 0 ? optC : optG, carry = 0;
  int actS[8] = {0}, actM[8] = {0}, actL = 0;
  for (int r = 0; r < 8; r++) {                 /* this task's own copies of the state */
    memcpy(ws[r], tierSmall.a[r], sizeof(AP) * (size_t)tierSmall.n[r]);
    memcpy(wm[r], tierMedium.a[r], sizeof(AP) * (size_t)tierMedium.n[r]);
  }
  uint8_t *over = s + optG;                       /* the overflow area after the page */
  for (int64_t pg = first; pg <= last; pg++) {
    uint64_t start = (uint64_t)pg * (uint64_t)optG;
    /* a chunk is filled before the one below it is culled, whose last turns may write into it; what the
       last page's last turns wrote past its end (carry bytes of the overflow area) is ORed in as it is filled */
    fill_chunk(s, over, start, 0, chunk, carry);
    int64_t ext = 0;
    for (int64_t c = 0; c < optG; c += chunk) {
      if (c + chunk < optG) fill_chunk(s, over, start, c + chunk, chunk, carry);
      int64_t e = tier_segment(&tierSmall, actS, s + c, start + (uint64_t)c, chunk, ws);
      if (c + chunk + e - optG > ext) ext = c + chunk + e - optG;
    }
    int64_t e = tier_segment(&tierMedium, actM, s, start, optG, wm);
    if (e > ext) ext = e;
    uint64_t top = 30 * (start + (uint64_t)optG);
    for (int k = 0; k < nlarge; k++) {
      if ((uint64_t)(large[k].p * large[k].p) >= top) break;
      if (k >= actL) { first_multiple(&large[k], start, &idx[k], &pos[k]); actL = k + 1; }
      cull(s, optG, &large[k], &idx[k], &pos[k]);
    }
    if (pg == 0) {
      s[0] |= 1;
      for (int g = 0; g < ngroups; g++)
        for (int k = 0; GROUPS[g][k]; k++) {
          int v = GROUPS[g][k];
          s[v / 30] &= (uint8_t)~(1u << POS30[v % 30]);
        }
    }
    total += count_page(s, start, optG);
    carry = ext;
  }
  if (carry > 0) memset(over, 0, (size_t)carry);
  return total;
}

static uint64_t run_task(int64_t first, int64_t last, uint8_t *s, int64_t *idx, uint8_t *pos) {
  uint64_t total = 0;
  int64_t chunk = optC > 0 ? optC : optG;
  int active = 0;      /* primes below this index have their next multiple in idx and pos (with -s 1) */
  for (int64_t pg = first; pg <= last; pg++) {
    uint64_t start = (uint64_t)pg * (uint64_t)optG;
    uint64_t top = 30 * (start + (uint64_t)optG);     /* values below this */
    int split = optC > 0 ? nsmall : 0;
    for (int64_t c = 0; c < optG; c += chunk) {
      uint64_t cs = start + (uint64_t)c;
      fill(s + c, cs, chunk);
      for (int k = 0; k < split; k++) {
        if ((uint64_t)(primes[k].p * primes[k].p) >= 30 * (cs + (uint64_t)chunk)) break;
        if (!optS || k >= active) first_multiple(&primes[k], cs, &idx[k], &pos[k]);
        if (k >= active) active = k + 1;
        if (optX != 2) cull_small(s + c, chunk, &primes[k], &idx[k], &pos[k]);
      }
    }
    for (int k = split; k < nprimes; k++) {
      if ((uint64_t)(primes[k].p * primes[k].p) >= top) break;
      if (!optS || k >= active) first_multiple(&primes[k], start, &idx[k], &pos[k]);
      if (k >= active) active = k + 1;
      if (optX != 1) cull_medium(s, optG, &primes[k], &idx[k], &pos[k]);
    }
    if (pg == 0) {                                       /* 1 is not prime; the pre-culled primes are */
      s[0] |= 1;
      for (int g = 0; g < ngroups; g++)
        for (int k = 0; GROUPS[g][k]; k++) {
          int v = GROUPS[g][k];
          s[v / 30] &= (uint8_t)~(1u << POS30[v % 30]);
        }
    }
    total += count_page(s, start, optG);   /* the small primes' state is now relative to the next page */
  }
  return total;
}

static void *worker(void *arg) {
  uint64_t *result = arg;
  void *mem = NULL;
  if (posix_memalign(&mem, 64, 2 * (size_t)optG + 64)) return NULL;   /* the page and its overflow area */
  uint8_t *s = mem;
  memset(s, 0, 2 * (size_t)optG + 64);
  int64_t *idx = malloc(sizeof(int64_t) * (size_t)(nprimes + 1));
  uint8_t *pos = malloc((size_t)nprimes + 1);
  AP *ws[8], *wm[8];
  for (int r = 0; r < 8; r++) {
    ws[r] = malloc(sizeof(AP) * (size_t)(tierSmall.n[r] + 1));
    wm[r] = malloc(sizeof(AP) * (size_t)(tierMedium.n[r] + 1));
  }
  uint64_t total = 0;
  for (;;) {
    pthread_mutex_lock(&lock);
    int64_t t = nextTask++;
    pthread_mutex_unlock(&lock);
    int64_t first = t * taskPages;
    if (first >= npages) break;
    int64_t last = first + taskPages - 1;
    if (last >= npages) last = npages - 1;
    total += optA ? run_task_aligned(first, last, s, idx, pos, ws, wm) : run_task(first, last, s, idx, pos);
  }
  *result = total;
  for (int r = 0; r < 8; r++) { free(ws[r]); free(wm[r]); }
  free(s); free(idx); free(pos);
  return NULL;
}

static uint64_t isqrt(uint64_t n) {
  uint64_t r = 0, bit = (uint64_t)1 << 62;
  while (bit > n) bit >>= 2;
  while (bit) {
    if (n >= r + bit) { n -= r + bit; r = (r >> 1) + bit; } else r >>= 1;
    bit >>= 2;
  }
  return r;
}

int main(int argc, char **argv) {
  int a = 1;
  for (; a + 1 < argc && argv[a][0] == '-'; a += 2) {
    long long v = atoll(argv[a + 1]);
    switch (argv[a][1]) {
      case 'k': optK = (int)v; break;   case 's': optS = (int)v; break;
      case 'g': optG = v; break;        case 'c': optC = v; break;
      case 'S': optSmall = v; break;    case 'P': optP = v; break;
      case 't': optT = (int)v; break;   case 'x': optX = (int)v; break;
      case 'a': optA = (int)v; break;
      default: fprintf(stderr, "unknown option %s\n", argv[a]); return 2;
    }
  }
  if (a >= argc) { fprintf(stderr, "usage: ceiling [options] LIMIT\n"); return 2; }
  X = strtoull(argv[a], NULL, 10);
  for (int v = 0; v < 30; v++) POS30[v] = -1;
  for (int k = 0; k < 8; k++) POS30[R[k]] = k;
  if (optG % 64 || optC % 64) { fprintf(stderr, "page and chunk sizes are multiples of 64\n"); return 2; }
  if (optC > 0 && optG % optC) { fprintf(stderr, "the page must be a multiple of the chunk\n"); return 2; }
  if (optSmall < 0) optSmall = optC;
  if (optA && optC > 0 && optSmall > optC) { fprintf(stderr, "-a 1: the small primes must be below the chunk\n"); return 2; }
  uint64_t small = 0;
  for (uint64_t v = 2; v <= 5 && v <= X; v++) small += (v != 4);
  if (X < 7) { printf("%llu\n", (unsigned long long)small); return 0; }

  int64_t chunk = optC > 0 ? optC : optG;
  make_patterns(chunk);

  /* the base primes: above the pre-culled ones, up to sqrt X */
  uint64_t root = isqrt(X);
  uint8_t *comp = calloc((size_t)root + 2, 1);
  primes = malloc(sizeof(Prime) * ((size_t)root / 2 + 8));
  nprimes = 0;
  for (uint64_t v = 2; v <= root; v++) {
    if (comp[v]) continue;
    for (uint64_t m = v * v; m <= root; m += v) comp[m] = 1;
    if (v > (uint64_t)maxPre) {
      Prime pr = {(int64_t)v, (int64_t)(v / 30), POS30[v % 30]};
      primes[nprimes++] = pr;
    }
  }
  free(comp);
  nsmall = 0;
  while (nsmall < nprimes && primes[nsmall].p < optSmall) nsmall++;
  if (optA) {                                    /* small below -S, medium below a page, large the rest */
    large = malloc(sizeof(Prime) * (size_t)(nprimes + 1));
    nlarge = 0;
    for (int k = 0; k < nprimes; k++) {
      if (optC > 0 && primes[k].p < optSmall) add_to(&tierSmall, &primes[k]);
      else if (primes[k].p < optG) add_to(&tierMedium, &primes[k]);
      else large[nlarge++] = primes[k];
    }
  }

  nbytes = X / 30 + 1;
  npages = (int64_t)((nbytes + (uint64_t)optG - 1) / (uint64_t)optG);
  taskPages = optT > 1 ? npages / (optT * 8) : npages;
  if (taskPages < 1) taskPages = 1;

  uint64_t total = 0;
  if (optT <= 1) {
    worker(&total);
  } else {
    pthread_t th[256];
    uint64_t res[256];
    int n = optT > 256 ? 256 : optT;
    for (int k = 0; k < n; k++) pthread_create(&th[k], NULL, worker, &res[k]);
    for (int k = 0; k < n; k++) { pthread_join(th[k], NULL); total += res[k]; }
  }
  printf("%llu\n", (unsigned long long)(total + small));
  return 0;
}
