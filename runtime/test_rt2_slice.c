/* Standalone test of RT-PERF2 2: fmn_vector_slice is inline for the common case (from 0, to within the length, one owner, elements without
   references, no move to a smaller block) and calls the general function (fmn_vector_slice_gen) otherwise. Counted program (-DFMN_RC -DFMN_STATS,
   also with -DFMN_MT). For every combination of the cases that decide the path (unique or shared; Int elements, Word8-sized elements, elements
   with references; capacity under and over 64; to below 0, 0, inside, equal to the length, above it; from 0, 1, negative) the result of
   fmn_vector_slice must equal that of fmn_vector_slice_gen on a copy made the same way: length, elements, whether it is the same object,
   the capacity, the count of the original, the counts of the elements, and nothing live at the end. The fast path must be taken (counted in
   fmn_n_inplace, the same way the general function counts an in place cut). */
#include <stdio.h>
#include <stddef.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_vector.h"

static int failures, checked;
static int c_kind, c_shared; static int64_t c_len, c_cap, c_from, c_to;           /* the case that is checked, for the message */
#define NEED(cond) do { if (!(cond)) { if (failures < 20) printf("FAIL line %d: %s (kind %d len %lld cap %lld from %lld to %lld %s)\n", __LINE__, #cond, c_kind, (long long)c_len, (long long)c_cap, (long long)c_from, (long long)c_to, c_shared ? "shared" : "unique"); failures++; } } while (0)

static fmn_ref box(int64_t v) { fmn_ref o = (fmn_ref)fmn_alloc(sizeof(fmn_hdr) + 8, 7, 0); *(int64_t *)(o + 1) = v; return o; }

/* a vector of the kind: 0 Int (8 bytes), 1 bytes, 2 references; len elements, at least cap capacity (grown by pushes) */
static fmn_ref make(int kind, int64_t len, int64_t cap) {
  fmn_ref v = fmn_vector_new(cap, kind == 0 ? 8 : kind == 1 ? 1 : 8, kind == 2 ? &fmn_vd_ref : NULL);
  int64_t i;
  for (i = 0; i < len; i++) {
    if (kind == 0) { int64_t x = i * 3 + 1; v = fmn_vector_push(&x, v, "test"); }
    else if (kind == 1) { uint8_t x = (uint8_t)(i * 7 + 1); v = fmn_vector_push(&x, v, "test"); }
    else { fmn_ref x = box(i * 3 + 1); v = fmn_vector_push(&x, v, "test"); }
  }
  return v;
}
static int64_t elem(int kind, fmn_ref v, int64_t i) {
  return kind == 0 ? FMN_VECTOR_AT(v, int64_t, i) : kind == 1 ? (int64_t)FMN_VECTOR_AT(v, uint8_t, i) : *(int64_t *)(FMN_VECTOR_AT(v, fmn_ref, i) + 1);
}

int main(void) {
  static const int64_t lens[] = { 0, 1, 5, 64, 65, 100, 300 }, caps[] = { 0, 8, 64, 65, 200, 1000 };
  static const int64_t froms[] = { 0, 1, -2 };
  size_t live0 = fmn_live_objects;
  int kind, shared;
  size_t li, ci, fi, ti;
  int64_t tos[16];
  for (kind = 0; kind < 3; kind++) for (shared = 0; shared < 2; shared++)
  for (li = 0; li < sizeof lens / sizeof *lens; li++) for (ci = 0; ci < sizeof caps / sizeof *caps; ci++) for (fi = 0; fi < 3; fi++) {
    int64_t len = lens[li], cap = caps[ci], from = froms[fi], nt = 0;
    tos[nt++] = -1000; tos[nt++] = -1; tos[nt++] = 0; tos[nt++] = len / 2; tos[nt++] = len - 1; tos[nt++] = len; tos[nt++] = len + 1; tos[nt++] = 100000;
    for (ti = 0; ti < (size_t)nt; ti++) {
      int64_t to = tos[ti], i, n2;
      fmn_ref a = make(kind, len, cap), b = make(kind, len, cap), ra, rb;
      c_kind = kind; c_shared = shared; c_len = len; c_cap = cap; c_from = from; c_to = to;
      int64_t cap_a = FMN_VECTOR(a)->cap;
      size_t inpl0 = fmn_n_inplace;
      if (shared) { FMN_RC_DUP(a); FMN_RC_DUP(b); }
      ra = fmn_vector_slice(from, to, a);
      rb = fmn_vector_slice_gen(from, to, b);
      checked++;
      NEED(FMN_VECTOR_LEN(ra) == FMN_VECTOR_LEN(rb));
      NEED((ra == a) == (rb == b));                               /* the same object in both or in neither */
      NEED(FMN_VECTOR(ra)->cap == FMN_VECTOR(rb)->cap);
      NEED(fmn_n_inplace - inpl0 == (shared ? 0u : 2u));          /* an in place cut counts one in each function */
      n2 = FMN_VECTOR_LEN(ra);
      for (i = 0; i < n2 && i < FMN_VECTOR_LEN(rb); i++) NEED(elem(kind, ra, i) == elem(kind, rb, i));
      if (shared) {                                                  /* the original still has its elements and one count less */
        NEED(a->rc == 1 && b->rc == 1 && FMN_VECTOR_LEN(a) == len && FMN_VECTOR(a)->cap == cap_a);
        for (i = 0; i < len; i++) NEED(elem(kind, a, i) == elem(kind, b, i));
      }
      if (kind == 0 && from == 0 && to >= 0 && to <= len && !shared && (cap_a <= 64 || to * 4 >= cap_a)) NEED(ra == a && FMN_VECTOR(ra)->cap == cap_a);   /* the fast path */
      fmn_drop(ra); if (shared) fmn_drop(a);                          /* the result, and the count the original kept */
      fmn_drop(rb); if (shared) fmn_drop(b);
    }
  }
  /* a unique vector sliced again and again by 1 (popping): length steps, same block, pushes afterwards do not copy */
  {
    int64_t k; fmn_ref v = make(0, 32, 32), w; c_kind = 0; c_shared = 0; c_len = 32; c_cap = 32; c_from = 0; c_to = 0;
    size_t copied0 = fmn_n_copied; int64_t x = 77;
    for (k = 31; k >= 0; k--) { w = fmn_vector_slice(0, k, v); NEED(w == v && FMN_VECTOR_LEN(w) == k); v = w; }
    NEED(FMN_VECTOR_LEN(v) == 0 && fmn_n_copied == copied0);
    v = fmn_vector_push(&x, v, "test"); NEED(FMN_VECTOR_LEN(v) == 1 && FMN_VECTOR_AT(v, int64_t, 0) == 77 && fmn_n_copied == copied0);
    fmn_drop(v);
  }
  /* a unique vector of references: the elements cut off are released (general path) */
  {
    fmn_ref v = make(2, 5, 8), e4 = FMN_VECTOR_AT(v, fmn_ref, 4), w; c_kind = 2; c_shared = 0; c_len = 5; c_cap = 8; c_from = 0; c_to = 2;
    fmn_dup(e4);
    w = fmn_vector_slice(0, 2, v);
    NEED(w == v && FMN_VECTOR_LEN(w) == 2 && e4->rc == 1);
    fmn_drop(e4); fmn_drop(w);
  }
  if (fmn_live_objects != live0) { printf("FAIL live %zu, before %zu\n", fmn_live_objects, live0); failures++; }
  if (failures == 0) printf("ok   fmn_vector_slice equals the general function in %d cases (unique and shared; Int, byte and reference elements; capacities, ends and starts)\n", checked);
  return failures != 0;
}
