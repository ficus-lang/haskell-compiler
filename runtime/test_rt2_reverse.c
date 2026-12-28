/* Standalone test of RT-PERF2 4: fmn_list_reverse (fmn_list.h), the kernel of List.reverse: the cells that have one owner are reused (nothing is
   allocated or freed for them), from the first cell with another owner on the rest is copied (as foldl (::) [] does), and the counts of the
   elements and of the cells are right at the end. Three layouts of a cell (what Firmiana.Mono.Layout makes of the class of the elements):
   scalar head { tail; Int }, reference head { head; tail }, and a head that is a struct of two references and a scalar { a; b; tail; Int }.
   For every layout and every length from 0 to 7: a list with one owner (the cells of the result are the cells of the list, no allocation), a list
   shared as a whole (the extra count is the caller's, as after a use that follows the call), a list whose cell k has a second owner for every k,
   two lists that share a tail, a static list (a list literal made at compile time: its count is FMN_IMMORTAL and it has no size class), and with
   -DFMN_MT also a list that was made shared (fmn_mt_share). The result must have the elements in reverse order, the original must be as it
   was where it has another owner, and no object is live at the end. Counted program (-DFMN_RC; FMN_COUNT_OBJECTS is defined below). */
#ifndef FMN_COUNT_OBJECTS
#define FMN_COUNT_OBJECTS 1
#endif
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#ifdef FMN_MT
#include "fmn_mt_cross.h"
#endif
#include "fmn_list.h"

static FMN_UNUSED int failures, checks;
#define NEED(cond) do { checks++; if (!(cond)) { if (failures < 20) printf("FAIL line %d: %s (layout %d, length %d, case %d)\n", __LINE__, #cond, c_layout, c_len, c_case); failures++; } } while (0)
static int c_layout, c_len, c_case;

/* the layouts: the size of a cell, the number of references, the class of the head */
static const size_t cell_bytes[3] = { 24, 24, 40 };
static const unsigned cell_nptr[3] = { 1, 2, 3 };

static fmn_ref box(int64_t v) { fmn_ref o = (fmn_ref)fmn_alloc(16, 7, 0); *(int64_t *)(o + 1) = v; return o; }
static int64_t unbox(fmn_ref o) { return *(int64_t *)(o + 1); }

/* a cell with the head i and the tail t (consumed) */
static fmn_ref cons(int layout, int64_t i, fmn_ref t) {
  fmn_ref c = (fmn_ref)fmn_alloc(cell_bytes[layout], 1u, cell_nptr[layout]);
  fmn_ref *r = (fmn_ref *)(void *)(c + 1);
  if (layout == 0) { r[0] = t; *(int64_t *)(void *)(r + 1) = i; }
  else if (layout == 1) { r[0] = box(i); r[1] = t; }
  else { r[0] = box(i); r[1] = box(i * 10); r[2] = t; *(int64_t *)(void *)(r + 3) = i * 100; }
  return c;
}
static fmn_ref tail_of(int layout, fmn_ref c) { return ((fmn_ref *)(void *)(c + 1))[cell_nptr[layout] - 1]; }
static int64_t head_of(int layout, fmn_ref c) {          /* checks that the other parts of the head agree with it */
  fmn_ref *r = (fmn_ref *)(void *)(c + 1);
  if (layout == 0) return *(int64_t *)(void *)(r + 1);
  if (layout == 1) return unbox(r[0]);
  { int64_t i = unbox(r[0]); if (unbox(r[1]) != i * 10 || *(int64_t *)(void *)(r + 3) != i * 100) return -999999; return i; }
}
static fmn_ref build(int layout, int n) { fmn_ref l = fmn_nil(); int i; for (i = n; i >= 1; i--) l = cons(layout, i, l); return l; }        /* 1 .. n */
static fmn_ref cell_at(int layout, fmn_ref l, int k) { while (k-- > 0) l = tail_of(layout, l); return l; }
/* the list has the elements first, first + step, ... (n of them) */
static int is_list(int layout, fmn_ref l, int first, int step, int n) {
  int i;
  for (i = 0; i < n; i++) { if (l->tag != 1u || head_of(layout, l) != first + i * step) return 0; l = tail_of(layout, l); }
  return l->tag == 0u;
}
static int is_reversed(int layout, fmn_ref r, int n) { return is_list(layout, r, n, -1, n); }

#define SIZE(layout) cell_bytes[layout], cell_nptr[layout]

int main(void) {
  size_t live0 = fmn_live_objects;
  int layout, n, k;
  for (layout = 0; layout < 3; layout++) for (n = 0; n <= 7; n++) {
    fmn_ref l, r, other, l2;
    size_t a0;
    c_layout = layout; c_len = n;
    /* 1: one owner: the cells are reused, nothing is allocated or freed */
    c_case = 1;
    l = build(layout, n); a0 = fmn_total_allocs;
    { fmn_ref cells[8]; int i; fmn_ref c = l; for (i = 0; i < n; i++) { cells[i] = c; c = tail_of(layout, c); }
      r = fmn_list_reverse(l, SIZE(layout));
      NEED(fmn_total_allocs == a0);
      NEED(is_reversed(layout, r, n));
      { fmn_ref d = r; for (i = n - 1; i >= 0; i--) { NEED(d == cells[i]); d = tail_of(layout, d); } } }
    fmn_drop(r);
    NEED(fmn_live_objects == live0);
    /* 2: shared as a whole: copied, the original is as it was and has one count less */
    c_case = 2;
    l = build(layout, n); fmn_dup(l); a0 = fmn_total_allocs;
    r = fmn_list_reverse(l, SIZE(layout));
    NEED(is_reversed(layout, r, n));
    NEED(is_list(layout, l, 1, 1, n));
    NEED((n == 0 || l->rc == 1) && fmn_total_allocs == a0 + (size_t)n);                 /* one new cell for each cell; the elements are counted again, not copied */
    fmn_drop(r); fmn_drop(l);
    NEED(fmn_live_objects == live0);
    /* 3: the cell k has a second owner: the cells before it are reused, it and the ones after it are copied */
    for (k = 0; k < n; k++) {
      c_case = 30 + k;
      l = build(layout, n); other = cell_at(layout, l, k); fmn_dup(other); a0 = fmn_total_allocs;
      r = fmn_list_reverse(l, SIZE(layout));
      NEED(is_reversed(layout, r, n));
      NEED(is_list(layout, other, k + 1, 1, n - k));                    /* the other owner's list is untouched */
      NEED(other->rc == 1);
      if (layout == 0) NEED(fmn_total_allocs == a0 + (size_t)(n - k));  /* one cell for each of the shared ones; the elements are scalars */
      fmn_drop(r); fmn_drop(other);
      NEED(fmn_live_objects == live0);
    }
    /* 4: two lists with one tail: the first is reversed (its cells before the tail are reused), the second is whole afterwards */
    c_case = 4;
    other = build(layout, n); fmn_dup(other);                          /* the shared tail: elements 1 .. n */
    l = cons(layout, 100, cons(layout, 101, other));
    l2 = cons(layout, 200, other);
    r = fmn_list_reverse(l, SIZE(layout));
    { int i; fmn_ref d = r; int ok = 1; for (i = n; i >= 1; i--) { if (head_of(layout, d) != i) ok = 0; d = tail_of(layout, d); }
      NEED(ok && head_of(layout, d) == 101 && head_of(layout, tail_of(layout, d)) == 100 && tail_of(layout, tail_of(layout, d))->tag == 0u); }
    NEED(l2->tag == 1u && head_of(layout, l2) == 200 && is_list(layout, tail_of(layout, l2), 1, 1, n));
    fmn_drop(r); fmn_drop(l2);
    NEED(fmn_live_objects == live0);
    /* 5: the empty list and one cell */
    c_case = 5;
    r = fmn_list_reverse(fmn_nil(), SIZE(layout)); NEED(r->tag == 0u); fmn_drop(r);
    NEED(fmn_live_objects == live0);
  }
  /* a static list (compile time data): its count is FMN_IMMORTAL, no size class; the copy has its own */
  {
    static struct { fmn_hdr h; fmn_ref t; int64_t s; } s3 = { { FMN_IMMORTAL, 1u, 1, 0 }, NULL, 3 }, s2 = { { FMN_IMMORTAL, 1u, 1, 0 }, NULL, 2 }, s1 = { { FMN_IMMORTAL, 1u, 1, 0 }, NULL, 1 };
    fmn_ref r;
    c_layout = 0; c_len = 3; c_case = 6;
    s3.t = fmn_nil(); s2.t = &s3.h; s1.t = &s2.h;
    r = fmn_list_reverse(&s1.h, SIZE(0));
    NEED(is_reversed(0, r, 3));
    NEED(is_list(0, &s1.h, 1, 1, 3));
    fmn_drop(r);
    NEED(fmn_live_objects == live0);
  }
#ifdef FMN_MT
  /* a list that is shared with other domains (its counts are atomic, its cells are never reused) */
  for (layout = 0; layout < 3; layout++) {
    fmn_ref l, r;
    c_layout = layout; c_len = 5; c_case = 7;
    l = build(layout, 5); fmn_mt_share(l);
    r = fmn_list_reverse(l, SIZE(layout));
    NEED(is_reversed(layout, r, 5));
    fmn_drop(r);
    NEED(fmn_live_objects == live0);
  }
#endif
  if (fmn_live_objects != live0) { printf("FAIL live objects %zu, before %zu\n", fmn_live_objects, live0); failures++; }
  if (failures == 0) printf("ok   fmn_list_reverse: cells reused while they have one owner, copied from the first shared cell on, counts right\n");
  return failures != 0;
}
