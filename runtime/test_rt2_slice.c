/* Standalone test of RT-PERF2 2: fic_vector_slice is inline for the common case (from 0, to within the length, one owner, elements without
   references, no move to a smaller block) and calls the general function (fic_vector_slice_gen) otherwise. Counted program (-DFIC_RC -DFIC_STATS,
   also with -DFIC_MT). For every combination of the cases that decide the path (unique or shared; Int elements, Word8-sized elements, elements
   with references; capacity under and over 64; to below 0, 0, inside, equal to the length, above it; from 0, 1, negative) the result of
   fic_vector_slice must equal that of fic_vector_slice_gen on a copy made the same way: length, elements, whether it is the same object,
   the capacity, the count of the original, the counts of the elements, and nothing live at the end. The fast path must be taken (counted in
   fic_n_inplace, the same way the general function counts an in place cut). */
#include <stdio.h>
#include <stddef.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#include "fic_vector.h"

static int failures, checked;
static int c_kind, c_shared; static int64_t c_len, c_cap, c_from, c_to;           /* the case that is checked, for the message */
#define NEED(cond) do { if (!(cond)) { if (failures < 20) printf("FAIL line %d: %s (kind %d len %lld cap %lld from %lld to %lld %s)\n", __LINE__, #cond, c_kind, (long long)c_len, (long long)c_cap, (long long)c_from, (long long)c_to, c_shared ? "shared" : "unique"); failures++; } } while (0)

static fic_ref box(int64_t v) { fic_ref o = (fic_ref)fic_alloc(sizeof(fic_hdr) + 8, 7, 0); *(int64_t *)(o + 1) = v; return o; }

/* a vector of the kind: 0 Int (8 bytes), 1 bytes, 2 references; len elements, at least cap capacity (grown by pushes) */
static fic_ref make(int kind, int64_t len, int64_t cap) {
  fic_ref v = fic_vector_new(cap, kind == 0 ? 8 : kind == 1 ? 1 : 8, kind == 2 ? &fic_vd_ref : NULL);
  int64_t i;
  for (i = 0; i < len; i++) {
    if (kind == 0) { int64_t x = i * 3 + 1; v = fic_vector_push(&x, v, "test"); }
    else if (kind == 1) { uint8_t x = (uint8_t)(i * 7 + 1); v = fic_vector_push(&x, v, "test"); }
    else { fic_ref x = box(i * 3 + 1); v = fic_vector_push(&x, v, "test"); }
  }
  return v;
}
static int64_t elem(int kind, fic_ref v, int64_t i) {
  return kind == 0 ? FIC_VECTOR_AT(v, int64_t, i) : kind == 1 ? (int64_t)FIC_VECTOR_AT(v, uint8_t, i) : *(int64_t *)(FIC_VECTOR_AT(v, fic_ref, i) + 1);
}

int main(void) {
  static const int64_t lens[] = { 0, 1, 5, 64, 65, 100, 300 }, caps[] = { 0, 8, 64, 65, 200, 1000 };
  static const int64_t froms[] = { 0, 1, -2 };
  size_t live0 = fic_live_objects;
  int kind, shared;
  size_t li, ci, fi, ti;
  int64_t tos[16];
  for (kind = 0; kind < 3; kind++) for (shared = 0; shared < 2; shared++)
  for (li = 0; li < sizeof lens / sizeof *lens; li++) for (ci = 0; ci < sizeof caps / sizeof *caps; ci++) for (fi = 0; fi < 3; fi++) {
    int64_t len = lens[li], cap = caps[ci], from = froms[fi], nt = 0;
    tos[nt++] = -1000; tos[nt++] = -1; tos[nt++] = 0; tos[nt++] = len / 2; tos[nt++] = len - 1; tos[nt++] = len; tos[nt++] = len + 1; tos[nt++] = 100000;
    for (ti = 0; ti < (size_t)nt; ti++) {
      int64_t to = tos[ti], i, n2;
      fic_ref a = make(kind, len, cap), b = make(kind, len, cap), ra, rb;
      c_kind = kind; c_shared = shared; c_len = len; c_cap = cap; c_from = from; c_to = to;
      int64_t cap_a = FIC_VECTOR(a)->cap;
      size_t inpl0 = fic_n_inplace;
      if (shared) { FIC_RC_DUP(a); FIC_RC_DUP(b); }
      ra = fic_vector_slice(from, to, a);
      rb = fic_vector_slice_gen(from, to, b);
      checked++;
      NEED(FIC_VECTOR_LEN(ra) == FIC_VECTOR_LEN(rb));
      NEED((ra == a) == (rb == b));                               /* the same object in both or in neither */
      NEED(FIC_VECTOR(ra)->cap == FIC_VECTOR(rb)->cap);
      NEED(fic_n_inplace - inpl0 == (shared ? 0u : 2u));          /* an in place cut counts one in each function */
      n2 = FIC_VECTOR_LEN(ra);
      for (i = 0; i < n2 && i < FIC_VECTOR_LEN(rb); i++) NEED(elem(kind, ra, i) == elem(kind, rb, i));
      if (shared) {                                                  /* the original still has its elements and one count less */
        NEED(a->rc == 1 && b->rc == 1 && FIC_VECTOR_LEN(a) == len && FIC_VECTOR(a)->cap == cap_a);
        for (i = 0; i < len; i++) NEED(elem(kind, a, i) == elem(kind, b, i));
      }
      if (kind == 0 && from == 0 && to >= 0 && to <= len && !shared && (cap_a <= 64 || to * 4 >= cap_a)) NEED(ra == a && FIC_VECTOR(ra)->cap == cap_a);   /* the fast path */
      fic_drop(ra); if (shared) fic_drop(a);                          /* the result, and the count the original kept */
      fic_drop(rb); if (shared) fic_drop(b);
    }
  }
  /* a unique vector sliced again and again by 1 (popping): length steps, same block, pushes afterwards do not copy */
  {
    int64_t k; fic_ref v = make(0, 32, 32), w; c_kind = 0; c_shared = 0; c_len = 32; c_cap = 32; c_from = 0; c_to = 0;
    size_t copied0 = fic_n_copied; int64_t x = 77;
    for (k = 31; k >= 0; k--) { w = fic_vector_slice(0, k, v); NEED(w == v && FIC_VECTOR_LEN(w) == k); v = w; }
    NEED(FIC_VECTOR_LEN(v) == 0 && fic_n_copied == copied0);
    v = fic_vector_push(&x, v, "test"); NEED(FIC_VECTOR_LEN(v) == 1 && FIC_VECTOR_AT(v, int64_t, 0) == 77 && fic_n_copied == copied0);
    fic_drop(v);
  }
  /* a unique vector of references: the elements cut off are released (general path) */
  {
    fic_ref v = make(2, 5, 8), e4 = FIC_VECTOR_AT(v, fic_ref, 4), w; c_kind = 2; c_shared = 0; c_len = 5; c_cap = 8; c_from = 0; c_to = 2;
    fic_dup(e4);
    w = fic_vector_slice(0, 2, v);
    NEED(w == v && FIC_VECTOR_LEN(w) == 2 && e4->rc == 1);
    fic_drop(e4); fic_drop(w);
  }
  if (fic_live_objects != live0) { printf("FAIL live %zu, before %zu\n", fic_live_objects, live0); failures++; }
  if (failures == 0) printf("ok   fic_vector_slice equals the general function in %d cases (unique and shared; Int, byte and reference elements; capacities, ends and starts)\n", checked);
  return failures != 0;
}
