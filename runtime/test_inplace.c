/* Standalone test of the S6 runtime (docs/STAGE4-S6.md), compiled with -DFMN_RC -DFMN_STATS: fmn_ja_set, fmn_ja_push and fmn_ja_take
   on unique and on shared arrays (raw and reference elements), and fmn_ap<n>_own on a unique and on a shared partial application.
   The counts are checked after every step and the program must end with no live object. */
#ifndef FMN_COUNT_OBJECTS
#define FMN_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_closure.h"
#include "fmn_jsarray.h"

static int failures;
#define CHECK(what, cond) do { if (!(cond)) { printf("FAIL %s\n", what); failures++; } else printf("ok   %s\n", what); } while (0)

static fmn_ref box(int64_t v) {                   /* a counted object with one scalar */
  fmn_ref o = (fmn_ref)fmn_alloc(sizeof(fmn_hdr) + 8, 7, 0);
  *(int64_t *)(o + 1) = v;
  return o;
}
static int64_t unbox(fmn_ref o) { return *(int64_t *)(o + 1); }

/* add3 a b c = a + b + c, with boxed a; consumes a */
static fmn_word add3(fmn_ref self, fmn_word a, fmn_word b, fmn_word c) {
  int64_t r = unbox(a.p) + b.i + c.i;
  (void)self;
  printf("     add3: the count of the boxed argument is %u\n", (unsigned)a.p->rc);
  fmn_drop(a.p);
  return fmn_w_i(r);
}
static const fmn_code add3_code = { (void (*)(void))add3, 3u FMN_CODE_OWN0 };
static fmn_clo add3_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &add3_code };

/* S7 part 3: a closure object { header, code, one captured box } with a second entry. `held x b = x + b`: the ordinary entry reads the
   captured box (the object keeps its count), the own entry takes it out of the object, frees the object and consumes the box */
typedef struct { fmn_hdr h; const fmn_code *code; fmn_ref r0; } held;
static fmn_word held_entry(fmn_ref self, fmn_word b) {
  printf("     held: the ordinary entry, the count of the captured box is %u\n", (unsigned)((held *)self)->r0->rc);
  return fmn_w_i(unbox(((held *)self)->r0) + b.i);
}
static fmn_word held_own(fmn_ref self, fmn_word b) {
  fmn_ref x = ((held *)self)->r0;
  int64_t r;
  FMN_STAT(fmn_n_clo_steal++);
  fmn_free_obj(self);
  printf("     held: the own entry, the count of the captured box is %u\n", (unsigned)x->rc);
  r = unbox(x) + b.i;
  fmn_drop(x);
  return fmn_w_i(r);
}
static const fmn_code held_code = { (void (*)(void))held_entry, 1u, (void (*)(void))held_own };
static fmn_ref mkheld(fmn_ref x) {
  held *k = (held *)fmn_alloc(sizeof(held), FMN_TAG_CLOSURE, 1);
  k->code = &held_code; k->r0 = x;
  return &k->h;
}

int main(void) {
  fmn_ref a, b, c, x, y, pap;
  fmn_word w;
  size_t live0 = fmn_live_objects;
  int64_t i;

  /* raw elements */
  a = fmn_ja_empty(FMN_TAG_VEC_RAW);
  for (i = 0; i < 6; i++) a = fmn_ja_push(fmn_w_i(i * 10), a);
  CHECK("push on a unique array: 6 elements, capacity 8", fmn_ja_length(a) == 6 && FMN_VEC(a)->cap == 8 && fmn_n_inplace == 4 && fmn_n_copied == 2);
  b = fmn_ja_set(2, fmn_w_i(99), a);
  CHECK("set on a unique array is in place", b == a && fmn_ja_data(a)[2].i == 99);
  fmn_dup(a);
  b = fmn_ja_set(3, fmn_w_i(77), a);
  CHECK("set on a shared array copies", b != a && fmn_ja_data(a)[3].i == 30 && fmn_ja_data(b)[3].i == 77 && a->rc == 1 && b->rc == 1);
  fmn_dup(a);
  c = fmn_ja_push(fmn_w_i(5), a);
  CHECK("push on a shared array copies", c != a && fmn_ja_length(a) == 6 && fmn_ja_length(c) == 7 && a->rc == 1);
  b = fmn_ja_set(9, fmn_w_i(1), b);
  CHECK("set out of range changes nothing", fmn_ja_length(b) == 6 && fmn_ja_data(b)[5].i == 50);
  fmn_drop(a); fmn_drop(b); fmn_drop(c);
  CHECK("raw arrays: nothing is live", fmn_live_objects == live0);

  /* reference elements */
  a = fmn_ja_empty(FMN_TAG_VEC_REF);
  for (i = 0; i < 5; i++) a = fmn_ja_push(fmn_w_p(box(i)), a);
  x = box(100);
  y = fmn_ja_data(a)[1].p;
  fmn_dup(y);                                      /* keep the old element to see its count */
  a = fmn_ja_set(1, fmn_w_p(x), a);
  CHECK("set in place drops the old element", fmn_ja_data(a)[1].p == x && y->rc == 1 && x->rc == 1);
  fmn_drop(y);
  fmn_dup(a);
  b = fmn_ja_set(0, fmn_w_p(box(200)), a);
  CHECK("the copy of a shared array counts the elements it shares", b != a && fmn_ja_data(a)[2].p->rc == 2 && fmn_ja_data(a)[0].p->rc == 1 && unbox(fmn_ja_data(b)[0].p) == 200);
  fmn_drop(b);
  CHECK("after the copy is dropped the elements are unique again", fmn_ja_data(a)[2].p->rc == 1);

  /* take: unique array */
  w = fmn_ja_take(3, a);
  CHECK("take from a unique array moves the element out", w.p->rc == 1 && unbox(w.p) == 3 && fmn_ja_data(a)[3].p == (fmn_ref)&fmn_nul0);
  a = fmn_ja_set(3, w, a);
  CHECK("the set after the take puts it back in place", unbox(fmn_ja_data(a)[3].p) == 3 && fmn_ja_data(a)[3].p->rc == 1);
  w = fmn_ja_take(4, a);
  fmn_drop(a);                                     /* a path without the set: the array with the placeholder is dropped */
  CHECK("an array with a placeholder can be dropped", unbox(w.p) == 4 && w.p->rc == 1);
  fmn_drop(w.p);
  CHECK("reference arrays: nothing is live", fmn_live_objects == live0);

  /* take: shared array */
  a = fmn_ja_empty(FMN_TAG_VEC_REF);
  for (i = 0; i < 3; i++) a = fmn_ja_push(fmn_w_p(box(i)), a);
  fmn_dup(a);
  w = fmn_ja_take(1, a);
  CHECK("take from a shared array gives a counted copy", w.p->rc == 2 && fmn_ja_data(a)[1].p == w.p);
  b = fmn_ja_set(1, w, a);
  CHECK("the set after it copies the array", b != a && fmn_ja_data(b)[1].p == fmn_ja_data(a)[1].p && fmn_ja_data(a)[1].p->rc == 2);
  fmn_drop(a); fmn_drop(b);
  CHECK("shared take: nothing is live", fmn_live_objects == live0);

  /* fmn_ap<n>_own: a unique partial application gives its argument up */
  x = box(1000);
  pap = fmn_ap1(&add3_clo.h, 1u, fmn_w_p(x)).p;
  CHECK("a partial application holds the argument", pap->tag == FMN_TAG_PAP && x->rc == 1);
  w = fmn_ap2_own(pap, 0u, fmn_w_i(20), fmn_w_i(3));
  CHECK("unique: the result, one steal (the count printed above is 1)", w.i == 1023 && fmn_n_pap_steal == 1);
  CHECK("unique: nothing is live", fmn_live_objects == live0);
  /* a shared partial application: the argument is shared with it during the call, the partial application survives */
  x = box(2000);
  pap = fmn_ap1(&add3_clo.h, 1u, fmn_w_p(x)).p;
  fmn_dup(pap);
  w = fmn_ap2_own(pap, 0u, fmn_w_i(20), fmn_w_i(3));
  CHECK("shared: the result, no steal (the count printed above is 2)", w.i == 2023 && fmn_n_pap_steal == 1 && pap->rc == 1 && x->rc == 1);
  w = fmn_ap2_own(pap, 0u, fmn_w_i(1), fmn_w_i(1));
  CHECK("then unique: stolen", w.i == 2002 && fmn_n_pap_steal == 2);
  /* not a partial application, and a partial application that is still partial */
  w = fmn_ap3_own(&add3_clo.h, 1u, fmn_w_p(box(1)), fmn_w_i(2), fmn_w_i(3));
  CHECK("a static closure is called and stays", w.i == 6 && add3_clo.h.rc == FMN_IMMORTAL - 1u);
  add3_clo.h.rc = FMN_IMMORTAL;                    /* (the test did not own a count on it) */
  x = box(5);
  pap = fmn_ap1(&add3_clo.h, 1u, fmn_w_p(x)).p;
  y = fmn_ap1_own(pap, 0u, fmn_w_i(6)).p;
  CHECK("one more argument: a partial application of the partial application", y->tag == FMN_TAG_PAP && x->rc == 1);
  w = fmn_ap1_own(y, 0u, fmn_w_i(7));
  CHECK("completed through both, both stolen (the count printed above is 1)", w.i == 18 && fmn_n_pap_steal == 4);
  CHECK("closures: nothing is live", fmn_live_objects == live0);

  /* fmn_ap<n>_own on a closure object with a second entry (S7 part 3) */
  y = mkheld(box(100));
  w = fmn_ap1_own(y, 0u, fmn_w_i(5));
  CHECK("unique closure: the own entry ran, the object and the box are gone", w.i == 105 && fmn_n_clo_steal == 1 && fmn_live_objects == live0);
  x = box(200);
  y = mkheld(x);
  fmn_dup(y);
  w = fmn_ap1_own(y, 0u, fmn_w_i(5));
  CHECK("shared closure: the ordinary entry ran, the object lost one count and keeps the box", w.i == 205 && fmn_n_clo_steal == 1 && y->rc == 1 && x->rc == 1);
  w = fmn_ap1(y, 0u, fmn_w_i(6));
  CHECK("a borrowing call never takes the box", w.i == 206 && fmn_n_clo_steal == 1 && y->rc == 1 && x->rc == 1);
  pap = fmn_ap1(&add3_clo.h, 1u, fmn_w_p(box(1))).p;       /* an under-applied call of a unique closure is not its own entry */
  fmn_drop(pap);
  w = fmn_ap1_own(y, 0u, fmn_w_i(7));
  CHECK("then unique: taken", w.i == 207 && fmn_n_clo_steal == 2 && fmn_live_objects == live0);

  printf("%d failure(s)\n", failures);
  return failures != 0 || fmn_shutdown() != 0;
}
