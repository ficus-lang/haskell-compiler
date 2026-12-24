/* Standalone test of RT-PERF1 part 3: a push onto a SHARED vector of n elements copies it with capacity n + 1 rounded up to a multiple of 4
   (not 2n: the pool never reuses a block of one size for another, so every level of a persistent use kept its own sizes); the copy is unique,
   so pushes onto it grow by doubling, and pushes onto a unique vector are untouched. Checked: the capacity for every n from 0 to 130, the
   contents of the copy and of the original, a unique vector still doubles, a shared push followed by a million unique pushes grows 20 times
   or less and moves less than three elements per push, and a persistent use (pushing 100 vectors of every length onto their common parent) peaks
   at 4 sizes of block above the parent's per distance, not at 2n. Counted: no object is live at the end. */
#ifndef FIC_COUNT_OBJECTS
#define FIC_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#include "fic_vector.h"

static int failures;
#define CHECK(what, cond) do { if (!(cond)) { printf("FAIL %s\n", what); failures++; } } while (0)
#define I64(v, i) FIC_VECTOR_AT(v, int64_t, i)

static fic_ref push_i(int64_t x, fic_ref v) { return fic_vector_push(&x, v, "test"); }

int main(void) {
  size_t live0 = fic_live_objects;
  int64_t n, i, caps, moved, cap_before, growths;
  fic_ref v, r, u;
  int ok;
  /* the capacity of the copy of a shared vector, for every length */
  ok = 1;
  for (n = 0; n <= 130; n++) {
    v = fic_vector_new(0, sizeof(int64_t), NULL);
    for (i = 0; i < n; i++) v = push_i(i * 3, v);
    FIC_RC_DUP(v);                                           /* shared: the count is 2 */
    r = push_i(-1, v);
    if (r == v || FIC_VECTOR(r)->len != n + 1 || FIC_VECTOR(v)->len != n) ok = 0;
    if (FIC_VECTOR(r)->cap != ((n + 4) & ~(int64_t)3)) { ok = 0; printf("cap %lld for n %lld\n", (long long)FIC_VECTOR(r)->cap, (long long)n); }
    for (i = 0; i < n; i++) if (I64(r, i) != i * 3 || I64(v, i) != i * 3) ok = 0;
    if (I64(r, n) != -1) ok = 0;
    FIC_RC_DROP(r); FIC_RC_DROP(v);
  }
  CHECK("capacity n + 1 rounded up to 4, contents, original untouched", ok);
  /* the pushes onto a unique vector double as before */
  u = fic_vector_new(0, sizeof(int64_t), NULL);
  ok = 1; growths = 0; cap_before = FIC_VECTOR(u)->cap;
  for (i = 0; i < 1000; i++) {
    u = push_i(i, u);
    if (FIC_VECTOR(u)->cap != cap_before) {
      if (cap_before >= 4 && FIC_VECTOR(u)->cap != 2 * cap_before) ok = 0;
      cap_before = FIC_VECTOR(u)->cap; growths++;
    }
  }
  CHECK("a unique vector still doubles", ok && growths <= 9);
  FIC_RC_DROP(u);
  /* a shared push, then a million pushes: linear */
  v = fic_vector_new(0, sizeof(int64_t), NULL);
  for (i = 0; i < 10; i++) v = push_i(i, v);
  FIC_RC_DUP(v);
  r = push_i(10, v);
  growths = 0; moved = 0; cap_before = FIC_VECTOR(r)->cap;
  for (i = 0; i < 1000000; i++) {
    r = push_i(i, r);
    if (FIC_VECTOR(r)->cap != cap_before) { growths++; moved += FIC_VECTOR(r)->len - 1; cap_before = FIC_VECTOR(r)->cap; }
  }
  CHECK("after a shared push a million pushes grow by doubling: at most 20 growths, under 3 moves for each", growths <= 20 && moved < 3000000 && FIC_VECTOR(r)->len == 1000011);
  FIC_RC_DROP(r); FIC_RC_DROP(v);
  /* a persistent use: from one parent, push onto it again and again: every copy has the capacity of the parent's length, rounded to 4 */
  v = fic_vector_new(0, sizeof(int64_t), NULL);
  for (i = 0; i < 100; i++) v = push_i(i, v);
  caps = 0;
  for (i = 0; i < 100; i++) { fic_ref c; FIC_RC_DUP(v); c = push_i(i, v); caps += FIC_VECTOR(c)->cap; FIC_RC_DROP(c); }
  CHECK("100 pushes onto one shared vector of 100 elements: capacity 104 each", caps == 100 * 104);
  FIC_RC_DROP(v);
  if (failures == 0) printf("ok   the capacity of a push onto a shared vector, doubling on a unique one, linear growth\n");
  return failures != 0 || fic_live_objects != live0 || fic_shutdown() != 0;
}
