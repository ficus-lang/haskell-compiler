/* Standalone test of runtime/fmn_vector.h (V1, docs/STAGE4-V1.md). As a counted program (-DFMN_RC -DFMN_STATS): every operation on a
   unique and on a shared vector, for the three element layouts (RAW scalars and structs of scalars, REF one reference, MAP a struct
   with a pointer map), growth, take, the counter of copies of shared vectors, the FMN_WARN_COPY line, and no live object at the end.
   Without -DFMN_RC (the oracle): every update copies and nothing is freed. */
#ifndef FMN_COUNT_OBJECTS
#define FMN_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include <stdio.h>
#include <stddef.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_vector.h"

static int failures;
#define CHECK(what, cond) do { if (!(cond)) { printf("FAIL %s\n", what); failures++; } else printf("ok   %s\n", what); } while (0)

static fmn_ref box(int64_t v) {                   /* a counted object with one scalar */
  fmn_ref o = (fmn_ref)fmn_alloc(sizeof(fmn_hdr) + 8, 7, 0);
  *(int64_t *)(o + 1) = v;
  return o;
}
static int64_t unbox(fmn_ref o) { return *(int64_t *)(o + 1); }

typedef struct { double x; double y; uint8_t on; } pt;                 /* RAW struct */
typedef struct { int64_t id; fmn_ref name; double w; fmn_ref tag; } rec;   /* MAP struct: two references */
static const uint16_t rec_off[2] = { offsetof(rec, name), offsetof(rec, tag) };
static const fmn_vdesc rec_desc = { 2u, rec_off };

#define I64(v, i) FMN_VECTOR_AT(v, int64_t, i)
#define REF(v, i) FMN_VECTOR_AT(v, fmn_ref, i)
#define REC(v, i) FMN_VECTOR_AT(v, rec, i)

static fmn_ref push_i(int64_t x, fmn_ref v) { return fmn_vector_push(&x, v, "test"); }
static fmn_ref set_i(int64_t i, int64_t x, fmn_ref v) { return fmn_vector_set(i, &x, v, "test"); }
static fmn_ref push_r(fmn_ref x, fmn_ref v) { return fmn_vector_push(&x, v, "test"); }
static fmn_ref set_r(int64_t i, fmn_ref x, fmn_ref v) { return fmn_vector_set(i, &x, v, "test"); }
static rec mkrec(int64_t id) { rec r; r.id = id; r.name = box(id * 10); r.w = (double)id / 2; r.tag = box(id * 100); return r; }
static fmn_ref push_rec(rec x, fmn_ref v) { return fmn_vector_push(&x, v, "test"); }

int main(void) {
  fmn_ref a, b, c, x, y;
  size_t live0 = fmn_live_objects;
  int64_t i, sum;
  rec r;
  pt p;
  (void)unbox; (void)y; (void)x; (void)c; (void)r;

  /* ---- RAW: Int ---- */
  a = fmn_vector_new(0, sizeof(int64_t), NULL);
  CHECK("an empty vector: length 0, a leaf for the drop", FMN_VECTOR_LEN(a) == 0 && a->nptr == 0 && a->tag == FMN_TAG_VECTOR);
  for (i = 0; i < 100; i++) a = push_i(i * 3, a);
  sum = 0; for (i = 0; i < 100; i++) sum += I64(a, i);
#ifdef FMN_RC
  CHECK("100 pushes: length 100, capacity 128, the elements", FMN_VECTOR_LEN(a) == 100 && FMN_VECTOR(a)->cap == 128 && sum == 3 * 4950);
#else
  CHECK("100 pushes: length 100, the elements", FMN_VECTOR_LEN(a) == 100 && sum == 3 * 4950);
#endif
#ifdef FMN_RC
  CHECK("growth is amortized: 6 moves (4, 8, .. 128), 94 pushes in place, no copy of a shared vector",
        fmn_n_copied == 6 && fmn_n_inplace == 94 && fmn_n_vcopy == 0);
  b = set_i(7, -1, a);
  CHECK("set on a unique vector is in place", b == a && I64(a, 7) == -1);
  fmn_dup(a);
  b = set_i(8, -2, a);
  CHECK("set on a shared vector copies; the original is unchanged and unique again", b != a && I64(a, 8) == 24 && I64(b, 8) == -2 && I64(b, 7) == -1 && a->rc == 1 && b->rc == 1 && fmn_n_vcopy == 1);
  CHECK("the copy has no spare capacity", FMN_VECTOR(b)->cap == 100);
  b = set_i(100, 5, b); b = set_i(-1, 5, b);
  CHECK("set out of range changes nothing", FMN_VECTOR_LEN(b) == 100 && I64(b, 99) == 297 && fmn_n_vcopy == 1);
  b = fmn_vector_swap(0, 99, b, "test");
  CHECK("swap on a unique vector is in place", I64(b, 0) == 297 && I64(b, 99) == 0);
  b = fmn_vector_swap(0, 100, b, "test"); b = fmn_vector_swap(-1, 3, b, "test"); b = fmn_vector_swap(5, 5, b, "test");
  CHECK("swap out of range, or of an element with itself, changes nothing", I64(b, 0) == 297 && I64(b, 5) == 15);
  fmn_dup(b);
  c = fmn_vector_swap(1, 2, b, "test");
  CHECK("swap on a shared vector copies", c != b && I64(c, 1) == 6 && I64(c, 2) == 3 && I64(b, 1) == 3 && fmn_n_vcopy == 2);
  fmn_drop(c);
  fmn_dup(a);
  c = push_i(1000, a);
  /* RT-PERF1 (3): the copy has capacity n + 1 rounded up to a multiple of 4 (it was 2n) */
  CHECK("push on a shared vector copies, with room to grow", c != a && FMN_VECTOR_LEN(c) == 101 && FMN_VECTOR_LEN(a) == 100 && FMN_VECTOR(c)->cap == 104 && fmn_n_vcopy == 3);
  fmn_drop(c);
  FMN_RC_DUP(a);                                            /* slice consumes its vector: keep a */
  c = fmn_vector_slice(10, 20, a);
  CHECK("slice 10 20: ten elements, a new vector", FMN_VECTOR_LEN(c) == 10 && I64(c, 0) == 30 && I64(c, 9) == 57 && c != a);
  fmn_drop(c);
  FMN_RC_DUP(a);                                            /* slice consumes its vector: keep a */
  c = fmn_vector_slice(-3, 1000, a);
  CHECK("slice -3 1000: the last three", FMN_VECTOR_LEN(c) == 3 && I64(c, 0) == 291);
  fmn_drop(c);
  FMN_RC_DUP(a);                                            /* slice consumes its vector: keep a */
  c = fmn_vector_slice(50, 40, a);
  CHECK("slice 50 40: empty", FMN_VECTOR_LEN(c) == 0);
#ifdef FMN_RC
  { fmn_ref u, w; int64_t cap0; size_t inpl0;
    u = fmn_vector_new(0, sizeof(int64_t), NULL);
    for (i = 0; i < 1000; i++) u = push_i(i, u);
    cap0 = FMN_VECTOR(u)->cap; inpl0 = fmn_n_inplace;
    w = fmn_vector_slice(300, 900, u);
    CHECK("slice of a unique vector: in place, the same object, the capacity stays", w == u && FMN_VECTOR_LEN(w) == 600 && I64(w, 0) == 300 && I64(w, 599) == 899 && FMN_VECTOR(w)->cap == cap0 && fmn_n_inplace == inpl0 + 1);
    u = push_i(-1, w);
    CHECK("a push after the trim does not copy", u == w && FMN_VECTOR_LEN(u) == 601 && I64(u, 600) == -1);
    w = fmn_vector_slice(-3, 10000, u);
    CHECK("slice from the end in place, a small result shrinks the block (len * 4 < cap)", FMN_VECTOR_LEN(w) == 3 && I64(w, 0) == 898 && I64(w, 2) == -1 && FMN_VECTOR(w)->cap < cap0);
    w = fmn_vector_slice(5, 2, w);
    CHECK("slice to empty", FMN_VECTOR_LEN(w) == 0);
    fmn_drop(w); }
  { fmn_ref u = fmn_vector_new(0, sizeof(fmn_ref), &fmn_vd_ref), e0, e2, w;
    for (i = 0; i < 5; i++) u = push_r(box(i), u);
    e0 = REF(u, 0); e2 = REF(u, 2); fmn_dup(e0); fmn_dup(e2);
    w = fmn_vector_slice(1, 4, u);
    CHECK("an in place slice drops the elements outside and keeps the others", w == u && FMN_VECTOR_LEN(w) == 3 && e0->rc == 1 && e2->rc == 2 && REF(w, 1) == e2);
    fmn_drop(e0); fmn_drop(e2); fmn_drop(w); }
#endif
  c = fmn_vector_append(c, a, "test");
  CHECK("append to a unique empty vector moves into a larger one", FMN_VECTOR_LEN(c) == 100 && I64(c, 99) == 297 && fmn_n_vcopy == 3);
  fmn_dup(c);                                                /* the same vector twice: one count for the owner, one for the borrower */
  x = fmn_vector_append(c, c, "test");
  CHECK("append v v: the vector is shared for the call, so it is copied; the elements are doubled", x != c && c->rc == 1 && FMN_VECTOR_LEN(x) == 200 && I64(x, 100) == 0 && I64(x, 199) == 297 && fmn_n_vcopy == 4);
  fmn_drop(c); c = x;
  FMN_RC_DUP(a);
  { fmn_ref u = fmn_vector_slice(0, 3, a), w;                 /* a == b with a count of 1 and no room: must not free b under the copy */
    w = fmn_vector_append(u, u, "test");
    CHECK("append u u with one count: copied, doubled, no use after free", w != NULL && FMN_VECTOR_LEN(w) == 6 && I64(w, 3) == I64(w, 0));
    fmn_drop(w); }
  fmn_dup(a);
  x = fmn_vector_append(a, b, "test");
  CHECK("append on a shared vector copies", x != a && FMN_VECTOR_LEN(x) == 200 && I64(x, 100) == 297 && a->rc == 1 && fmn_n_vcopy == 6);
  fmn_drop(x); fmn_drop(a); fmn_drop(b); fmn_drop(c);
  CHECK("Int vectors: nothing is live", fmn_live_objects == live0);

  /* ---- RAW: Bool (one byte) and a struct of scalars ---- */
  a = fmn_vector_new(1000, 1, NULL);
  { uint8_t f = 0, t = 1; for (i = 0; i < 1000; i++) a = fmn_vector_push(&f, a, "test"); for (i = 0; i < 1000; i += 7) a = fmn_vector_set(i, &t, a, "test"); }
  sum = 0; for (i = 0; i < 1000; i++) sum += FMN_VECTOR_AT(a, uint8_t, i);
  CHECK("a vector of 1000 bytes with capacity given: no growth, 143 set", FMN_VECTOR(a)->cap == 1000 && sum == 143);
  fmn_drop(a);
  a = fmn_vector_new(0, sizeof(pt), NULL);
  for (i = 0; i < 10; i++) { p.x = (double)i; p.y = (double)i * 0.5; p.on = (uint8_t)(i & 1); a = fmn_vector_push(&p, a, "test"); }
  a = fmn_vector_swap(2, 9, a, "test");
  CHECK("a vector of structs of scalars: stored flat, swapped whole", FMN_VECTOR(a)->esize == sizeof(pt) && FMN_VECTOR_AT(a, pt, 2).y == 4.5 && FMN_VECTOR_AT(a, pt, 2).on == 1 && FMN_VECTOR_AT(a, pt, 9).x == 2.0);
  fmn_drop(a);
  CHECK("raw vectors: nothing is live", fmn_live_objects == live0);

  /* ---- REF: one reference per element ---- */
  a = fmn_vector_new(0, sizeof(fmn_ref), &fmn_vd_ref);
  for (i = 0; i < 5; i++) a = push_r(box(i), a);
  CHECK("a vector of references is not a leaf", a->nptr == 1);
  x = box(100);
  y = REF(a, 1); fmn_dup(y);
  a = set_r(1, x, a);
  CHECK("set in place drops the old element", REF(a, 1) == x && y->rc == 1 && x->rc == 1);
  fmn_drop(y);
  fmn_dup(a);
  b = set_r(0, box(200), a);
  CHECK("the copy of a shared vector counts the elements it shares", b != a && REF(a, 2)->rc == 2 && REF(a, 0)->rc == 1 && unbox(REF(b, 0)) == 200);
  x = box(7);
  b = set_r(77, x, b);
  CHECK("set out of range releases the element", fmn_live_objects == live0 + 2 + 5 + 1);
  fmn_drop(b);
  CHECK("after the copy is dropped the elements are unique again", REF(a, 2)->rc == 1);
  fmn_vector_take(3, a, &x);
  CHECK("take from a unique vector moves the element out and leaves a placeholder", x->rc == 1 && unbox(x) == 3 && REF(a, 3) == (fmn_ref)&fmn_nul0);
  a = set_r(3, x, a);
  CHECK("the set after the take puts it back in place", unbox(REF(a, 3)) == 3 && REF(a, 3)->rc == 1);
  fmn_vector_take(4, a, &x);
  fmn_drop(a);
  CHECK("a vector with a placeholder can be dropped", unbox(x) == 4 && x->rc == 1);
  fmn_drop(x);
  a = fmn_vector_new(0, sizeof(fmn_ref), &fmn_vd_ref);
  for (i = 0; i < 3; i++) a = push_r(box(i), a);
  fmn_dup(a);
  fmn_vector_take(1, a, &x);
  CHECK("take from a shared vector gives a counted copy", x->rc == 2 && REF(a, 1) == x);
  b = set_r(1, x, a);
  CHECK("the set after it copies the vector", b != a && REF(b, 1) == REF(a, 1) && REF(a, 1)->rc == 2);
  FMN_RC_DUP(a);                                            /* slice consumes its vector: keep a */
  c = fmn_vector_slice(1, 3, a);
  CHECK("a slice counts its elements", REF(c, 0)->rc == 3 && REF(c, 1)->rc == 3);
  c = fmn_vector_append(c, b, "test");
  CHECK("append counts the elements it takes from the borrowed vector", FMN_VECTOR_LEN(c) == 5 && REF(a, 0)->rc == 3 && REF(a, 1)->rc == 4);
  fmn_drop(a); fmn_drop(b); fmn_drop(c);
  CHECK("reference vectors: nothing is live", fmn_live_objects == live0);

  /* ---- MAP: a struct with two references ---- */
  a = fmn_vector_new(0, sizeof(rec), &rec_desc);
  for (i = 0; i < 6; i++) a = push_rec(mkrec(i), a);
  CHECK("a vector of structs with references: 6 elements, 12 objects held", FMN_VECTOR_LEN(a) == 6 && fmn_live_objects == live0 + 13 && REC(a, 5).w == 2.5);
  r = mkrec(50);
  a = fmn_vector_set(2, &r, a, "test");
  CHECK("set in place drops both references of the old element", fmn_live_objects == live0 + 13 && REC(a, 2).id == 50);
  fmn_dup(a);
  b = fmn_vector_swap(0, 5, a, "test");
  CHECK("a copy counts exactly the reference words", REC(a, 1).name->rc == 2 && REC(a, 1).tag->rc == 2 && REC(b, 0).id == 5 && REC(a, 0).id == 0);
  fmn_vector_take(1, b, &r);
  CHECK("take from a unique vector of structs: both references moved, placeholders left", r.name->rc == 2 && REC(b, 1).name == (fmn_ref)&fmn_nul0 && REC(b, 1).tag == (fmn_ref)&fmn_nul0 && r.id == 1);
  r.id = 11;
  b = fmn_vector_set(1, &r, b, "test");
  CHECK("and put back in place", REC(b, 1).id == 11 && REC(b, 1).name->rc == 2);
  fmn_drop(a);
  CHECK("the elements of the copy are unique after the original is dropped", REC(b, 1).name->rc == 1 && REC(b, 3).tag->rc == 1);
  fmn_drop(b);
  CHECK("struct vectors: nothing is live", fmn_live_objects == live0);

  /* ---- growth of a unique large vector is realloc (block > 256 bytes: malloc'd, class 0), pooled blocks move; contents and counts stay ---- */
  { size_t allocs0 = fmn_total_allocs, copied0 = fmn_n_copied, vcopy0 = fmn_n_vcopy; int64_t k; int ok = 1;
    a = fmn_vector_new(0, sizeof(int64_t), NULL);
    for (k = 0; k < 100000; k++) a = push_i(k * 7, a);
    for (k = 0; k < 100000; k++) if (I64(a, k) != k * 7) ok = 0;
    CHECK("RAW, 100000 pushes: every element after each growth", ok && FMN_VECTOR_LEN(a) == 100000 && FMN_VECTOR(a)->cap == 131072 && a->nptr == 0 && a->tag == FMN_TAG_VECTOR);
    CHECK("RAW growth by realloc: one allocation per pooled size only (<= 6), 15 growths counted, none from sharing", fmn_total_allocs - allocs0 <= 6 && fmn_n_copied - copied0 >= 15 && fmn_n_vcopy == vcopy0 && fmn_live_objects == live0 + 1);
    fmn_drop(a);
    CHECK("RAW: dropped", fmn_live_objects == live0);
    a = fmn_vector_new(0, sizeof(fmn_ref), &fmn_vd_ref);
    for (k = 0; k < 5000; k++) a = push_r(box(k), a);
    ok = 1; for (k = 0; k < 5000; k++) if (unbox(REF(a, k)) != k || REF(a, k)->rc != 1) ok = 0;
    CHECK("REF, 5000 pushes: elements and counts after each growth, the pointer map kept", ok && FMN_VECTOR(a)->desc == &fmn_vd_ref && fmn_live_objects == live0 + 5001);
    fmn_dup(a);
    b = push_r(box(-1), a);                                  /* shared: copies (counted), the original stays intact and unique again */
    CHECK("REF: a shared large vector still copies on push", b != a && FMN_VECTOR_LEN(a) == 5000 && FMN_VECTOR_LEN(b) == 5001 && a->rc == 1 && REF(a, 4999)->rc == 2 && fmn_n_vcopy == vcopy0 + 1);
    fmn_drop(a); fmn_drop(b);
    CHECK("REF: nothing is live", fmn_live_objects == live0);
    a = fmn_vector_new(0, sizeof(rec), &rec_desc);
    for (k = 0; k < 3000; k++) a = push_rec(mkrec(k), a);
    ok = 1; for (k = 0; k < 3000; k++) if (REC(a, k).id != k || unbox(REC(a, k).name) != k * 10 || unbox(REC(a, k).tag) != k * 100) ok = 0;
    CHECK("MAP, 3000 pushes: elements and the pointer map after each growth", ok && FMN_VECTOR(a)->desc == &rec_desc && fmn_live_objects == live0 + 6001);
    fmn_drop(a);
    CHECK("MAP: nothing is live", fmn_live_objects == live0);
    a = fmn_vector_new(0, sizeof(int64_t), NULL);
    for (k = 0; k < 40; k++) a = push_i(k, a);
    b = fmn_vector_new(0, sizeof(int64_t), NULL);
    for (k = 0; k < 5000; k++) b = push_i(k, b);
    a = fmn_vector_append(a, b, "test");                     /* unique, no room: grows with append's rule */
    ok = 1; for (k = 0; k < 40; k++) if (I64(a, k) != k) ok = 0;
    for (k = 0; k < 5000; k++) if (I64(a, 40 + k) != k) ok = 0;
    CHECK("append to a unique vector grows by realloc: contents", ok && FMN_VECTOR_LEN(a) == 5040 && FMN_VECTOR(a)->cap >= 5040 && FMN_VECTOR_LEN(b) == 5000);
    fmn_drop(a); fmn_drop(b);
    CHECK("append: nothing is live", fmn_live_objects == live0);
  }

  /* ---- a vector of vectors, and the drop without recursion ---- */
  a = fmn_vector_new(0, sizeof(fmn_ref), &fmn_vd_ref);
  for (i = 0; i < 2000; i++) { b = fmn_vector_new(0, sizeof(fmn_ref), &fmn_vd_ref); b = push_r(a, b); a = b; }   /* 2000 deep */
  fmn_drop(a);
  CHECK("a chain of 2000 nested vectors is dropped", fmn_live_objects == live0);

  /* ---- FMN_WARN_COPY ---- */
  CHECK("copies of shared vectors so far", fmn_n_vcopy == 10);
#else
  /* the oracle: every update copies, nothing is freed */
  b = set_i(7, -1, a);
  CHECK("no counts: set copies", b != a && I64(a, 7) == 21 && I64(b, 7) == -1);
  c = push_i(5, b);
  CHECK("no counts: push copies", c != b && FMN_VECTOR_LEN(b) == 100 && FMN_VECTOR_LEN(c) == 101);
  c = fmn_vector_swap(0, 1, c, "test");
  CHECK("no counts: swap copies", I64(c, 0) == 3 && I64(c, 1) == 0 && I64(b, 0) == 0);
  x = fmn_vector_append(a, b, "test");
  CHECK("no counts: append copies", x != a && FMN_VECTOR_LEN(x) == 200 && FMN_VECTOR_LEN(a) == 100);
  x = fmn_vector_slice(-2, 100, x);
  CHECK("slice", FMN_VECTOR_LEN(x) == 0);
  a = fmn_vector_new(0, sizeof(rec), &rec_desc);
  for (i = 0; i < 3; i++) a = push_rec(mkrec(i), a);
  fmn_vector_take(1, a, &r);
  CHECK("no counts: take is a read", r.id == 1 && REC(a, 1).name == r.name);
  (void)p; (void)live0; (void)push_r; (void)set_r;
#endif
  printf("%d failures\n", failures);
  return failures != 0 || (
#ifdef FMN_RC
    fmn_shutdown()
#else
    0
#endif
  );
}
