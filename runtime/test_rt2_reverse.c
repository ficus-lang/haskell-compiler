/* Standalone test of RT-PERF2 4: fic_list_reverse (fic_list.h), the kernel of List.reverse: the cells that have one owner are reused (nothing is
   allocated or freed for them), from the first cell with another owner on the rest is copied (as foldl (::) [] does), and the counts of the
   elements and of the cells are right at the end. Three layouts of a cell (what Ficus.Mono.Layout makes of the class of the elements):
   scalar head { tail; Int }, reference head { head; tail }, and a head that is a struct of two references and a scalar { a; b; tail; Int }.
   For every layout and every length from 0 to 7: a list with one owner (the cells of the result are the cells of the list, no allocation), a list
   shared as a whole (the extra count is the caller's, as after a use that follows the call), a list whose cell k has a second owner for every k,
   two lists that share a tail, a static list (a list literal made at compile time: its count is FIC_IMMORTAL and it has no size class), and with
   -DFIC_MT also a list that was made shared (fic_mt_share). The result must have the elements in reverse order, the original must be as it
   was where it has another owner, and no object is live at the end. Counted program (-DFIC_RC; FIC_COUNT_OBJECTS is defined below). */
#ifndef FIC_COUNT_OBJECTS
#define FIC_COUNT_OBJECTS 1
#endif
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#ifdef FIC_MT
#include "fic_mt_cross.h"
#endif
#include "fic_list.h"

static int failures, checks;
#define NEED(cond) do { checks++; if (!(cond)) { if (failures < 20) printf("FAIL line %d: %s (layout %d, length %d, case %d)\n", __LINE__, #cond, c_layout, c_len, c_case); failures++; } } while (0)
static int c_layout, c_len, c_case;

/* the layouts: the size of a cell, the number of references, the class of the head */
static const size_t cell_bytes[3] = { 24, 24, 40 };
static const unsigned cell_nptr[3] = { 1, 2, 3 };

static fic_ref box(int64_t v) { fic_ref o = (fic_ref)fic_alloc(16, 7, 0); *(int64_t *)(o + 1) = v; return o; }
static int64_t unbox(fic_ref o) { return *(int64_t *)(o + 1); }

/* a cell with the head i and the tail t (consumed) */
static fic_ref cons(int layout, int64_t i, fic_ref t) {
  fic_ref c = (fic_ref)fic_alloc(cell_bytes[layout], 1u, cell_nptr[layout]);
  fic_ref *r = (fic_ref *)(void *)(c + 1);
  if (layout == 0) { r[0] = t; *(int64_t *)(void *)(r + 1) = i; }
  else if (layout == 1) { r[0] = box(i); r[1] = t; }
  else { r[0] = box(i); r[1] = box(i * 10); r[2] = t; *(int64_t *)(void *)(r + 3) = i * 100; }
  return c;
}
static fic_ref tail_of(int layout, fic_ref c) { return ((fic_ref *)(void *)(c + 1))[cell_nptr[layout] - 1]; }
static int64_t head_of(int layout, fic_ref c) {          /* checks that the other parts of the head agree with it */
  fic_ref *r = (fic_ref *)(void *)(c + 1);
  if (layout == 0) return *(int64_t *)(void *)(r + 1);
  if (layout == 1) return unbox(r[0]);
  { int64_t i = unbox(r[0]); if (unbox(r[1]) != i * 10 || *(int64_t *)(void *)(r + 3) != i * 100) return -999999; return i; }
}
static fic_ref build(int layout, int n) { fic_ref l = fic_nil(); int i; for (i = n; i >= 1; i--) l = cons(layout, i, l); return l; }        /* 1 .. n */
static fic_ref cell_at(int layout, fic_ref l, int k) { while (k-- > 0) l = tail_of(layout, l); return l; }
/* the list has the elements first, first + step, ... (n of them) */
static int is_list(int layout, fic_ref l, int first, int step, int n) {
  int i;
  for (i = 0; i < n; i++) { if (l->tag != 1u || head_of(layout, l) != first + i * step) return 0; l = tail_of(layout, l); }
  return l->tag == 0u;
}
static int is_reversed(int layout, fic_ref r, int n) { return is_list(layout, r, n, -1, n); }

#define SIZE(layout) cell_bytes[layout], cell_nptr[layout]

int main(void) {
  size_t live0 = fic_live_objects;
  int layout, n, k;
  for (layout = 0; layout < 3; layout++) for (n = 0; n <= 7; n++) {
    fic_ref l, r, other, l2;
    size_t a0;
    c_layout = layout; c_len = n;
    /* 1: one owner: the cells are reused, nothing is allocated or freed */
    c_case = 1;
    l = build(layout, n); a0 = fic_total_allocs;
    { fic_ref cells[8]; int i; fic_ref c = l; for (i = 0; i < n; i++) { cells[i] = c; c = tail_of(layout, c); }
      r = fic_list_reverse(l, SIZE(layout));
      NEED(fic_total_allocs == a0);
      NEED(is_reversed(layout, r, n));
      { fic_ref d = r; for (i = n - 1; i >= 0; i--) { NEED(d == cells[i]); d = tail_of(layout, d); } } }
    fic_drop(r);
    NEED(fic_live_objects == live0);
    /* 2: shared as a whole: copied, the original is as it was and has one count less */
    c_case = 2;
    l = build(layout, n); fic_dup(l); a0 = fic_total_allocs;
    r = fic_list_reverse(l, SIZE(layout));
    NEED(is_reversed(layout, r, n));
    NEED(is_list(layout, l, 1, 1, n));
    NEED((n == 0 || l->rc == 1) && fic_total_allocs == a0 + (size_t)n);                 /* one new cell for each cell; the elements are counted again, not copied */
    fic_drop(r); fic_drop(l);
    NEED(fic_live_objects == live0);
    /* 3: the cell k has a second owner: the cells before it are reused, it and the ones after it are copied */
    for (k = 0; k < n; k++) {
      c_case = 30 + k;
      l = build(layout, n); other = cell_at(layout, l, k); fic_dup(other); a0 = fic_total_allocs;
      r = fic_list_reverse(l, SIZE(layout));
      NEED(is_reversed(layout, r, n));
      NEED(is_list(layout, other, k + 1, 1, n - k));                    /* the other owner's list is untouched */
      NEED(other->rc == 1);
      if (layout == 0) NEED(fic_total_allocs == a0 + (size_t)(n - k));  /* one cell for each of the shared ones; the elements are scalars */
      fic_drop(r); fic_drop(other);
      NEED(fic_live_objects == live0);
    }
    /* 4: two lists with one tail: the first is reversed (its cells before the tail are reused), the second is whole afterwards */
    c_case = 4;
    other = build(layout, n); fic_dup(other);                          /* the shared tail: elements 1 .. n */
    l = cons(layout, 100, cons(layout, 101, other));
    l2 = cons(layout, 200, other);
    r = fic_list_reverse(l, SIZE(layout));
    { int i; fic_ref d = r; int ok = 1; for (i = n; i >= 1; i--) { if (head_of(layout, d) != i) ok = 0; d = tail_of(layout, d); }
      NEED(ok && head_of(layout, d) == 101 && head_of(layout, tail_of(layout, d)) == 100 && tail_of(layout, tail_of(layout, d))->tag == 0u); }
    NEED(l2->tag == 1u && head_of(layout, l2) == 200 && is_list(layout, tail_of(layout, l2), 1, 1, n));
    fic_drop(r); fic_drop(l2);
    NEED(fic_live_objects == live0);
    /* 5: the empty list and one cell */
    c_case = 5;
    r = fic_list_reverse(fic_nil(), SIZE(layout)); NEED(r->tag == 0u); fic_drop(r);
    NEED(fic_live_objects == live0);
  }
  /* a static list (compile time data): its count is FIC_IMMORTAL, no size class; the copy has its own */
  {
    static struct { fic_hdr h; fic_ref t; int64_t s; } s3 = { { FIC_IMMORTAL, 1u, 1, 0 }, NULL, 3 }, s2 = { { FIC_IMMORTAL, 1u, 1, 0 }, NULL, 2 }, s1 = { { FIC_IMMORTAL, 1u, 1, 0 }, NULL, 1 };
    fic_ref r;
    c_layout = 0; c_len = 3; c_case = 6;
    s3.t = fic_nil(); s2.t = &s3.h; s1.t = &s2.h;
    r = fic_list_reverse(&s1.h, SIZE(0));
    NEED(is_reversed(0, r, 3));
    NEED(is_list(0, &s1.h, 1, 1, 3));
    fic_drop(r);
    NEED(fic_live_objects == live0);
  }
#ifdef FIC_MT
  /* a list that is shared with other domains (its counts are atomic, its cells are never reused) */
  for (layout = 0; layout < 3; layout++) {
    fic_ref l, r;
    c_layout = layout; c_len = 5; c_case = 7;
    l = build(layout, 5); fic_mt_share(l);
    r = fic_list_reverse(l, SIZE(layout));
    NEED(is_reversed(layout, r, 5));
    fic_drop(r);
    NEED(fic_live_objects == live0);
  }
#endif
  if (fic_live_objects != live0) { printf("FAIL live objects %zu, before %zu\n", fic_live_objects, live0); failures++; }
  if (failures == 0) printf("ok   fic_list_reverse: cells reused while they have one owner, copied from the first shared cell on, counts right\n");
  return failures != 0;
}
