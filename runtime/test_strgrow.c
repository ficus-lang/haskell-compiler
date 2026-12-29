/* test_strgrow.c -- STR-4 (docs/notes/STR-4.md): ++, cons and join that consume an operand (fmn_strgrow.h), against plain copies.
     1. 20,000 random operations (or argv[1]) on 12 strings of all kinds (short, long, with room, views, literals, shared, in the position cache), each
        result compared with the text made by copying; every other holder keeps its text; layout, NUL and units of every string;
     2. work: appends, prepends, both ends, a queue (dropLeft 1, ++), a join in a fold and `s ++ right 300 s` move at most 6 bytes for each byte of the result;
     3. `right 300 text ++ ""` lets the text go; growth over 2 MB (a huge block), and nothing live at the end. */
#define FMN_COUNT_OBJECTS 1
#include <stdio.h>
static size_t moved;                                 /* the bytes of long copies */
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
static void *count_cpy(void *d, const void *s, size_t n) { if (n > 200) moved += n; return memcpy(d, s, n); }
static void *count_move(void *d, const void *s, size_t n) { if (n > 200) moved += n; return memmove(d, s, n); }
#define memcpy count_cpy
#define memmove count_move
#include "fmn_string.h"
#include "fmn_num.h"
#include "fmn_format.h"
#include "fmn_closure.h"
#include "fmn_case.h"
#include "fmn_strview.h"
#include "fmn_ustring.h"
#include "fmn_strgrow.h"
#include "fmn_strgrow_join.h"
#include "fmn_strgrow_us.h"

static fmn_ref none;                                 /* the empty separator */
#define K 12
static fmn_ref v[K]; static char *m[K]; static int64_t ml[K];
static int bad;
static uint64_t seed = 88172645463325252ull;
static uint32_t rnd(uint32_t n) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return (uint32_t)(seed >> 33) % n; }

static int sound(fmn_ref r) {
  const fmn_string *t = FMN_STR(r), *p = r->nptr ? FMN_STR(FMN_STRVIEW(r)->parent) : t;
  if (t->data[t->len] != 0 || t->units != fmn_str_units_of(t->data, t->len)) return 0;
  if (r->nptr && (p->h.nptr != 0 || t->data + t->len != p->data + p->len)) return 0;
  return p->data == p->bytes || (p->data >= FMN_SG_LO(p) && (size_t)(p->data - FMN_SG_LO(p) + p->len) <= FMN_SG_CAP(p));
}
static void put(int i, fmn_ref r, char *t, int64_t n) { v[i] = r; free(m[i]); m[i] = t; ml[i] = n; }      /* v[i]'s old count was given away */
static char *cat(const char *a, int64_t x, const char *b, int64_t y, const char *c, int64_t z) {
  char *r = (char *)malloc((size_t)(x + y + z) + 1);
  memcpy(r, a, (size_t)x); memcpy(r + x, b, (size_t)y); memcpy(r + x + y, c, (size_t)z); return r;
}
static fmn_ref piece(void) {
  static const char *cs[4] = { "a", "\xC3\xA9", "\xE4\xB8\xAD", "\xF0\x9F\x98\x80" };
  char b[1600]; int64_t o = 0; uint32_t n = rnd(4) ? rnd(12) : rnd(400), only = rnd(2);
  while (n--) { const char *c = cs[only ? 0 : rnd(4)]; int64_t l = (int64_t)strlen(c); memcpy(b + o, c, (size_t)l); o += l; }
  return fmn_str_new(b, o);
}
static fmn_ref cell(fmn_ref a, fmn_ref b) { return fmn_us_cons_cell(a, b); }

static void random_ops(int rounds) {
  int r, i, j, k;
  for (i = 0; i < K; i++) { v[i] = piece(); ml[i] = FMN_STR(v[i])->len; m[i] = cat(FMN_STR(v[i])->data, ml[i], "", 0, "", 0); }
  for (r = 0; r < rounds && !bad; r++) {
    fmn_ref x; char *t; int64_t n;
    i = (int)rnd(K); j = (int)rnd(K); k = (int)rnd(K);
    switch (rnd(12)) {
    case 0: case 1:                                  /* v[i] = v[i] ++ v[j]: j == i needs a count of its own */
      t = cat(m[i], ml[i], m[j], ml[j], "", 0); n = ml[i] + ml[j]; x = fmn_dup(v[j]); put(i, fmn_str_append_l(v[i], x), t, n); fmn_drop(x); break;
    case 2: case 3:
      t = cat(m[j], ml[j], m[i], ml[i], "", 0); n = ml[i] + ml[j]; x = fmn_dup(v[j]); put(i, fmn_str_append_r(x, v[i]), t, n); fmn_drop(x); break;
    case 4: x = piece(); n = FMN_STR(x)->len + ml[i]; 
      if (rnd(2)) { t = cat(m[i], ml[i], FMN_STR(x)->data, FMN_STR(x)->len, "", 0); put(i, fmn_str_append_lr(v[i], x), t, n); }
      else { t = cat(FMN_STR(x)->data, FMN_STR(x)->len, m[i], ml[i], "", 0); put(i, fmn_str_append_lr(x, v[i]), t, n); } break;
    case 5: t = cat("\xF0\x9F\x98\x80", 4, m[i], ml[i], "", 0); n = ml[i] + 4; put(i, fmn_us_cons_r(0x1F600u, v[i]), t, n); break;
    case 6: {                                        /* join sep of v[i] and two others, v[i] at any place; the list, a tail of it or v[i] may have a second owner */
      fmn_ref sep = rnd(2) ? fmn_dup(none) : rnd(3) ? piece() : fmn_dup(v[rnd(3) ? j : i]), l = fmn_nil(), y = NULL, z = NULL; char *t1, *st = cat(FMN_STR(sep)->data, FMN_STR(sep)->len, "", 0, "", 0);
      int at = (int)rnd(3), q, w[3]; int64_t sl = FMN_STR(sep)->len, n1;
      w[at] = i; w[(at + 1) % 3] = j; w[(at + 2) % 3] = k;
      t = cat(m[w[0]], ml[w[0]], st, sl, m[w[1]], ml[w[1]]); n = ml[w[0]] + sl + ml[w[1]];
      t1 = t; n1 = n; t = cat(t1, n1, st, sl, m[w[2]], ml[w[2]]); n = n1 + sl + ml[w[2]]; free(t1); free(st);
      for (q = 2; q >= 0; q--) { l = cell(q == at ? v[i] : fmn_dup(v[w[q]]), l); if (y == NULL && rnd(9) == 0) y = fmn_dup(l); }
      if (y != NULL) z = fmn_us_join(none, y);
      x = fmn_us_join_r(sep, l);
      if (y != NULL) {                               /* the list of the second owner is what it was */
        l = fmn_us_join(none, y);
        if (FMN_STR(l)->len != FMN_STR(z)->len || memcmp(FMN_STR(l)->data, FMN_STR(z)->data, (size_t)FMN_STR(l)->len) != 0) { printf("FAIL round %d: a list with a second owner changed\n", r); bad = 1; }
        fmn_drop(l); fmn_drop(y); fmn_drop(z);
      }
      fmn_drop(sep); put(i, x, t, n); break; }
    case 7: { int64_t u = FMN_STR(v[j])->units, f = u == 0 ? 0 : (int64_t)rnd((uint32_t)u); int h; f = fmn_us_at(v[j], f, &h);      /* a suffix, often a view; fills the cache */
      x = fmn_sv_suffix(v[j], f, fmn_str_units_of(m[j] + f, ml[j] - f)); t = cat(m[j] + f, ml[j] - f, "", 0, "", 0); n = ml[j] - f; fmn_drop(v[i]); put(i, x, t, n); break; }
    case 10: case 11: { int64_t u = FMN_STR(v[i])->units, f = u == 0 ? 0 : (int64_t)rnd((uint32_t)u); int h;      /* v[i] ++ a suffix of it, and the other way round */
      f = fmn_us_at(v[i], f, &h); x = fmn_sv_suffix(v[i], f, fmn_str_units_of(m[i] + f, ml[i] - f)); n = 2 * ml[i] - f;
      if (rnd(2)) { t = cat(m[i], ml[i], m[i] + f, ml[i] - f, "", 0); put(i, fmn_str_append_lr(v[i], x), t, n); }
      else { t = cat(m[i] + f, ml[i] - f, m[i], ml[i], "", 0); put(i, fmn_str_append_lr(x, v[i]), t, n); } break; }
    case 8: x = fmn_dup(v[j]); t = cat(m[j], ml[j], "", 0, "", 0); n = ml[j]; fmn_drop(v[i]); put(i, x, t, n); break;
    default: if (ml[i] > 20000 || rnd(8) == 0) { x = piece(); t = cat(FMN_STR(x)->data, FMN_STR(x)->len, "", 0, "", 0); n = FMN_STR(x)->len; fmn_drop(v[i]); put(i, x, t, n); }
    }
    for (k = 0; k < K; k++) if (ml[k] > 60000) { x = fmn_str_new("", 0); fmn_drop(v[k]); put(k, x, cat("", 0, "", 0, "", 0), 0); }
    for (k = 0; k < K; k++) if (FMN_STR(v[k])->len != ml[k] || memcmp(FMN_STR(v[k])->data, m[k], (size_t)ml[k]) != 0 || (k == i && !sound(v[k])))
      { printf("FAIL round %d string %d after an operation on %d\n", r, k, i); bad = 1; }
  }
  for (i = 0; i < K; i++) { if (!sound(v[i])) bad = 1; fmn_drop(v[i]); free(m[i]); }
}

static void work(const char *name, int kind, int n, int64_t limit) {
  static const char tok[] = "abcdefgh";
  fmn_ref t = fmn_str_new(tok, 8), s = fmn_str_new("", 0), x; int i; int64_t total = 0;
  if (kind == 3 || kind == 5 || kind == 6) for (i = 0; i < 1000; i++) s = fmn_str_append_l(s, t);
  moved = 0;
  for (i = 0; i < n; i++) {
    if (kind == 0) s = fmn_str_append_l(s, t);
    if (kind == 1) s = fmn_str_append_r(t, s);
    if (kind == 2) s = i & 1 ? fmn_str_append_l(s, t) : fmn_str_append_r(t, s);
    if (kind == 3) { x = fmn_us_slice(8, FMN_STR(s)->units, s); fmn_drop(s); s = fmn_str_append_l(x, t); }
    if (kind == 4) s = fmn_us_join_r(none, cell(s, cell(fmn_dup(t), fmn_nil())));
    if (kind == 7) s = fmn_us_join_r(none, cell(fmn_dup(t), cell(s, fmn_nil())));
    if (kind == 8) { s = fmn_us_join_r(t, cell(fmn_dup(t), cell(s, cell(fmn_dup(t), fmn_nil())))); total += 24; }
    if (kind == 5 || kind == 6) { x = fmn_us_slice(-300, FMN_STR(s)->units, s); s = kind == 5 ? fmn_str_append_lr(s, x) : fmn_str_append_lr(x, s); total += 292; }
    total += 8;
  }
  if (!sound(s) || (int64_t)moved > limit * total) { printf("FAIL %s: %lu bytes moved for %ld\n", name, (unsigned long)moved, (long)total); bad = 1; }
  else printf("ok   %s\n", name);
  fmn_drop(s); fmn_drop(t);
}

/* `right 300 text ++ ""` of a text with room keeps no more than its own few hundred bytes */
static void keepcopy(void) {
  fmn_ref t = fmn_str_new("abcdefgh", 8), s = fmn_str_new("", 0), x; int i;
  for (i = 0; i < 100000; i++) s = fmn_str_append_l(s, t);
  x = fmn_us_slice(-300, FMN_STR(s)->units, s); fmn_drop(s); x = fmn_str_append_l(x, none);
  i = x->nptr == 0 && FMN_STR(x)->len == 300 && sound(x) && (FMN_STR(x)->data == FMN_STR(x)->bytes || FMN_SG_CAP(FMN_STR(x)) <= 1200);
  printf("%s keepcopy\n", i ? "ok  " : "FAIL"); if (!i) bad = 1;
  fmn_drop(x); fmn_drop(t);
}

int main(int argc, char **argv) {
  setvbuf(stdout, NULL, _IOLBF, 0);
  none = fmn_str_new("", 0);
  random_ops(argc > 1 ? atoi(argv[1]) : 20000); printf("%s random operations\n", bad ? "FAIL" : "ok  ");
  work("append", 0, 400000, 6); work("prepend", 1, 400000, 6); work("both ends", 2, 400000, 6); work("queue", 3, 400000, 6); work("join", 4, 400000, 6);
  work("join, the last", 7, 400000, 6); work("join, the middle", 8, 100000, 6);
  work("a view of the left operand", 5, 20000, 6); work("a view of the right operand", 6, 20000, 6);
  keepcopy();
  fmn_us_release(); fmn_drop(none);
  printf("%s live %lu\n", fmn_live_objects == 0 ? "ok  " : "FAIL", (unsigned long)fmn_live_objects);
  fflush(stdout);     /* Windows has no line buffering: the report of fmn_shutdown on stderr comes after these lines */
  return bad || fmn_live_objects != 0 || fmn_shutdown();
}
