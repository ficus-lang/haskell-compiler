/* sievestream.c -- what the Firmiana compiler should emit for SieveStream.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 sievestream.c -o sievestream
 *
 * The incremental odds-only Sieve of Eratosthenes with a tree merge of the streams of
 * composites, all of it closure streams (no memoization, every stream is consumed once).
 * What it tests:
 *   - CIS monomorphized twice: `CIS Int` (hd is a scalar, 1 reference) and
 *     `CIS (CIS Int)` (hd is a reference, 2 references); same size, so a dead cell of one
 *     can be the reuse token for the other;
 *   - closures with different captures behind one type `() -> CIS a`, called through the
 *     code pointer at a fixed offset: layout { header, code, captured references,
 *     captured scalars } (tag FMN_TAG_CLOSURE; the generic drop skips the code pointer);
 *   - a closure that captures nothing is a static immortal object (oddprms, primes);
 *   - calling a closure consumes it: when unique its captures are moved out and its
 *     memory is the reuse token for the next closure of the same size built by the
 *     function it calls (passed as `ktok`); cells are reused the same way (`ctok`);
 *   - the as-patterns (xs, ys, cs) in the Elm source: a whole cell captured by a closure
 *     instead of being taken apart (merge GT branch, testprm), so no dup is needed;
 *   - nested generator instances: oddprms() builds the base primes with another oddprms();
 *   - self tail call of testprm as a loop.
 * Sizes (bytes): cell 24 (Cis and CisS), closures 16 (none), 24 (one reference),
 * 32 (two references, reference + scalar, or two scalars).
 */
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include "fmnrt.h"

typedef struct Clo { fmn_hdr h; fmn_ref (*fn)(struct Clo *); } Clo;
typedef struct Cis { fmn_hdr h; fmn_ref tl; int64_t hd; } Cis;     /* CIS Int */
typedef struct CisS { fmn_hdr h; fmn_ref tl; fmn_ref hd; } CisS;   /* CIS (CIS Int) */
typedef struct Clo1 { Clo c; fmn_ref a; } Clo1;                    /* one reference */
typedef struct Clo2 { Clo c; fmn_ref a, b; } Clo2;                 /* two references */
typedef struct CloRN { Clo c; fmn_ref a; int64_t n; } CloRN;       /* reference, scalar */
typedef struct CloNN { Clo c; int64_t p, adv; } CloNN;             /* two scalars */
#define TAG_CIS 4
#define TAG_CISS 5

static fmn_ref call0(fmn_ref c) { return ((Clo *)c)->fn((Clo *)c); }   /* consumes c */
static void tok_free(void *t) { if (t != NULL) fmn_free_obj(t); }

static void *clo_alloc(void *tok, size_t bytes, uint16_t nptr, fmn_ref (*fn)(Clo *)) {
  Clo *k = tok != NULL ? (Clo *)tok : (Clo *)fmn_alloc(bytes, FMN_TAG_CLOSURE, nptr);
  k->h.tag = FMN_TAG_CLOSURE; k->h.nptr = nptr; k->fn = fn;
  return k;
}
static fmn_ref cis_alloc(void *tok, fmn_ref tl, int64_t hd) {
  Cis *c = tok != NULL ? (Cis *)tok : (Cis *)fmn_alloc(sizeof(Cis), TAG_CIS, 1);
  c->h.tag = TAG_CIS; c->h.nptr = 1; c->tl = tl; c->hd = hd;
  return (fmn_ref)c;
}
static fmn_ref cisS_alloc(void *tok, fmn_ref hd, fmn_ref tl) {
  CisS *c = tok != NULL ? (CisS *)tok : (CisS *)fmn_alloc(sizeof(CisS), TAG_CISS, 2);
  c->h.tag = TAG_CISS; c->h.nptr = 2; c->tl = tl; c->hd = hd;
  return (fmn_ref)c;
}

/* Taking things apart: results are owned; the result is the memory as a reuse token if
   the object was unique (its references were moved), else NULL (dup'ed, count lowered). */
static void *cis_take(Cis *c, fmn_ref *tl) {
  *tl = c->tl;
  if (c->h.rc == 1) return c;
  fmn_dup(*tl); c->h.rc--; return NULL;
}
static void *cisS_take(CisS *c, fmn_ref *hd, fmn_ref *tl) {
  *hd = c->hd; *tl = c->tl;
  if (c->h.rc == 1) return c;
  fmn_dup(*hd); fmn_dup(*tl); c->h.rc--; return NULL;
}
static void *clo1_open(Clo *k, fmn_ref *a) {
  *a = ((Clo1 *)k)->a;
  if (k->h.rc == 1) return k;
  fmn_dup(*a); k->h.rc--; return NULL;
}
static void *clo2_open(Clo *k, fmn_ref *a, fmn_ref *b) {
  *a = ((Clo2 *)k)->a; *b = ((Clo2 *)k)->b;
  if (k->h.rc == 1) return k;
  fmn_dup(*a); fmn_dup(*b); k->h.rc--; return NULL;
}
static void *cloRN_open(Clo *k, fmn_ref *a, int64_t *n) {
  *a = ((CloRN *)k)->a; *n = ((CloRN *)k)->n;
  if (k->h.rc == 1) return k;
  fmn_dup(*a); k->h.rc--; return NULL;
}
static void *cloNN_open(Clo *k) {                         /* scalars only: nothing to move */
  if (k->h.rc == 1) return k;
  k->h.rc--; return NULL;
}

/* ---- merge (CIS x xtl as xs) (CIS y ytl as ys) ---------------------------------------- */
static fmn_ref mergeLT(Clo *self);
static fmn_ref mergeEQ(Clo *self);
static fmn_ref mergeGT(Clo *self);

static fmn_ref mergeW(fmn_ref xsr, fmn_ref ysr, void *ktok) {      /* xs, ys owned */
  Cis *xs = (Cis *)xsr, *ys = (Cis *)ysr;
  int64_t x = xs->hd, y = ys->hd;
  fmn_ref xtl, ytl; void *ctok; Clo2 *k;
  if (x < y) {                                      /* CIS x (\() -> merge (xtl()) ys) */
    ctok = cis_take(xs, &xtl);
    k = (Clo2 *)clo_alloc(ktok, sizeof(Clo2), 2, mergeLT); k->a = xtl; k->b = ysr;
    return cis_alloc(ctok, (fmn_ref)k, x);
  } else if (x == y) {                              /* CIS x (\() -> merge (xtl()) (ytl())) */
    ctok = cis_take(xs, &xtl);
    tok_free(cis_take(ys, &ytl));
    k = (Clo2 *)clo_alloc(ktok, sizeof(Clo2), 2, mergeEQ); k->a = xtl; k->b = ytl;
    return cis_alloc(ctok, (fmn_ref)k, x);
  }
  ctok = cis_take(ys, &ytl);                        /* CIS y (\() -> merge xs (ytl())): xs whole */
  k = (Clo2 *)clo_alloc(ktok, sizeof(Clo2), 2, mergeGT); k->a = xsr; k->b = ytl;
  return cis_alloc(ctok, (fmn_ref)k, y);
}
static fmn_ref mergeLT(Clo *self) { fmn_ref a, b; void *t = clo2_open(self, &a, &b); return mergeW(call0(a), b, t); }
static fmn_ref mergeEQ(Clo *self) { fmn_ref a, b; void *t = clo2_open(self, &a, &b); return mergeW(call0(a), call0(b), t); }
static fmn_ref mergeGT(Clo *self) { fmn_ref a, b; void *t = clo2_open(self, &a, &b); return mergeW(a, call0(b), t); }

/* ---- pmult bp: the odd multiples of bp from bp*bp, step 2*bp -------------------------- */
static fmn_ref pmltThunk(Clo *self);
static fmn_ref pmltW(int64_t p, int64_t adv, void *ktok) {
  CloNN *k = (CloNN *)clo_alloc(ktok, sizeof(CloNN), 0, pmltThunk); k->p = p; k->adv = adv;
  return cis_alloc(NULL, (fmn_ref)k, p);
}
static fmn_ref pmltThunk(Clo *self) {
  int64_t p = ((CloNN *)self)->p, adv = ((CloNN *)self)->adv;
  void *t = cloNN_open(self);
  return pmltW(FMN_ADD64(p, adv), adv, t);
}
static fmn_ref pmult(int64_t bp) { return pmltW(FMN_MUL64(bp, bp), FMN_ADD64(bp, bp), NULL); }

/* ---- allmlts (CIS bp bptl): CIS Int -> CIS (CIS Int) ---------------------------------- */
static fmn_ref allmltsThunk(Clo *self);
static fmn_ref allmltsW(fmn_ref in, void *ktok) {                  /* in owned */
  Cis *c = (Cis *)in; int64_t bp = c->hd; fmn_ref tl;
  void *ctok = cis_take(c, &tl);                    /* the Cis cell becomes the CisS cell */
  Clo1 *k = (Clo1 *)clo_alloc(ktok, sizeof(Clo1), 1, allmltsThunk); k->a = tl;
  return cisS_alloc(ctok, pmult(bp), (fmn_ref)k);
}
static fmn_ref allmltsThunk(Clo *self) { fmn_ref a; void *t = clo1_open(self, &a); return allmltsW(call0(a), t); }

/* ---- pairs (CIS frst tls): merges the first two streams of a stream of streams -------- */
static fmn_ref pairsThunk(Clo *self);
static fmn_ref pairsW(fmn_ref in, void *ktok) {                    /* in owned */
  fmn_ref frst, tls, scnd, tlss;
  void *ctok = cisS_take((CisS *)in, &frst, &tls);
  fmn_ref second = call0(tls);                      /* let (CIS scnd tlss) = tls() */
  void *t2 = cisS_take((CisS *)second, &scnd, &tlss);
  Clo1 *k = (Clo1 *)clo_alloc(ktok, sizeof(Clo1), 1, pairsThunk); k->a = tlss;
  tok_free(t2);
  return cisS_alloc(ctok, mergeW(frst, scnd, NULL), (fmn_ref)k);
}
static fmn_ref pairsThunk(Clo *self) { fmn_ref a; void *t = clo1_open(self, &a); return pairsW(call0(a), t); }

/* ---- cmpsts (CIS (CIS hd tl) tls): the tree merge of all the composites --------------- */
static fmn_ref cmpThunk(Clo *self);
static fmn_ref cmpstsW(fmn_ref in) {                               /* in owned */
  fmn_ref h, tls, tl; int64_t hd;
  void *ctok = cisS_take((CisS *)in, &h, &tls);
  hd = ((Cis *)h)->hd;
  tok_free(cis_take((Cis *)h, &tl));
  {
    Clo2 *k = (Clo2 *)clo_alloc(NULL, sizeof(Clo2), 2, cmpThunk); k->a = tl; k->b = tls;
    return cis_alloc(ctok, (fmn_ref)k, hd);          /* the CisS cell becomes the Cis cell */
  }
}
static fmn_ref cmpThunk(Clo *self) {                  /* \() -> merge (tl()) (cmpsts (pairs (tls()))) */
  fmn_ref a, b; void *t = clo2_open(self, &a, &b);
  fmn_ref left = call0(a);
  return mergeW(left, cmpstsW(pairsW(call0(b), NULL)), t);
}

/* ---- testprm n (CIS hd tl as cs): the odd numbers that are not composite --------------- */
static fmn_ref testThunk(Clo *self);
static fmn_ref testprmW(int64_t n, fmn_ref csr, void *ktok) {      /* cs owned; self tail call = loop */
  for (;;) {
    Cis *cs = (Cis *)csr;
    if (n < cs->hd) {                                /* CIS n (\() -> testprm (n + 2) cs) */
      CloRN *k = (CloRN *)clo_alloc(ktok, sizeof(CloRN), 1, testThunk); k->a = csr; k->n = n + 2;
      return cis_alloc(NULL, (fmn_ref)k, n);
    } else {
      fmn_ref tl; tok_free(cis_take(cs, &tl));
      csr = call0(tl); n += 2;
    }
  }
}
static fmn_ref testThunk(Clo *self) {
  fmn_ref a; int64_t n; void *t = cloRN_open(self, &a, &n);
  return testprmW(n, a, t);
}

/* ---- oddprms () and primesStream (): closures that capture nothing are static --------- */
static fmn_ref oddThunk(Clo *self);
static fmn_ref primesThunk(Clo *self);
static Clo static_odd = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, oddThunk };
static Clo static_primes = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, primesThunk };

static fmn_ref oddprms(void) { return cis_alloc(NULL, fmn_dup((fmn_ref)&static_odd), 3); }
static fmn_ref oddThunk(Clo *self) {                  /* \() -> testprm 5 (cmpsts (allmlts (oddprms ()))) */
  fmn_drop((fmn_ref)self);
  return testprmW(5, cmpstsW(allmltsW(oddprms(), NULL)), NULL);
}
static fmn_ref primesThunk(Clo *self) { fmn_drop((fmn_ref)self); return oddprms(); }
static fmn_ref primesStream(void) { return cis_alloc(NULL, fmn_dup((fmn_ref)&static_primes), 2); }

static int64_t countCISTo(int64_t n, fmn_ref cisr) {
  int64_t cnt = 0;
  for (;;) {
    Cis *c = (Cis *)cisr; fmn_ref tl;
    if (c->hd > n) { fmn_drop(cisr); return cnt; }
    tok_free(cis_take(c, &tl));
    cnt++;
    cisr = call0(tl);
  }
}
static int64_t countPrimesTo(int64_t n) { return countCISTo(n, primesStream()); }

int main(int argc, char **argv) {
  volatile int64_t limit = argc > 1 ? atoll(argv[1]) : 5000000;     /* optional limit, e.g. 100000000 */
  const int NUMLOOPS = 1;
  int64_t answer, sink = 0; size_t allocs; int i; clock_t strt, stop;
  fmn_total_allocs = 0;
  strt = clock();
  answer = countPrimesTo(limit);
  allocs = fmn_total_allocs;
  sink = answer; (void)i;
  stop = clock();
  printf("Found %lld Hamming numbers to %lld inclusive.\r\n", (long long)answer, (long long)limit);
  printf("(%d loops in %ld milliseconds, check %lld; %zu allocations per run, %zu objects still live)\r\n",
         NUMLOOPS, (long)((stop - strt) * 1000L / CLOCKS_PER_SEC), (long long)sink, allocs, fmn_live_objects);
  return fmn_live_objects == 0 ? 0 : 1;
}
