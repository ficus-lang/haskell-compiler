/* test_strview.c -- STR-3: suffix views (fmn_strview.h; docs/notes/STR-3.md lists the invariants checked here). A counted program
   (-DFMN_RC -DFMN_STATS: nothing may be live at the end); with -DFMN_DROP_ALL the views are left to fmn_shutdown's layout check.
     1. every suffix of texts of one to four byte characters, short and long, against a copy made by hand: text, NUL, length, units;
        a view exactly from FMN_SV_MIN bytes on and when the start is no half character; the parent owns its text; views of views;
     2. release in both orders, also of a view of a view;
     3. literals as parents: the count goes up and comes back;
     4. ==, compare, append, cons, trimLeft, right, and slices with an end, of views; trim and trimRight: a view when nothing is cut at the
        right, else a copy; white space only, the empty text and literals;
     5. the position cache: index scans over views, its count is on the parent, and it does not move when a loop makes new views;
     6. the copy rule: how much an uncons loop may keep alive, that a shared text is never copied, that the cache lets go, and that a loop
        which throws the rest away (uncons s, then dropLeft 1 s) copies at most the length of the text;
     7. FMN_DROP_ALL's check finds a wrong view. */
#ifndef FMN_COUNT_OBJECTS
#define FMN_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_string.h"
#include "fmn_num.h"
#include "fmn_format.h"
#include "fmn_closure.h"
#include "fmn_case.h"
#include "fmn_strview.h"
#include "fmn_ustring.h"

static int bad;
static void ok(const char *what, int c) { printf("%s %s\n", c ? "ok  " : "FAIL", what); if (!c) bad = 1; }
#define NEED(c) do { if (!(c)) { if (fails < 5) printf("FAIL line %d: %s\n", __LINE__, #c); fails++; } } while (0)
#define PARENT(v) (FMN_STRVIEW(v)->parent)

/* n characters; kind 0 to 3: all of one to four bytes; 4: a mix */
static fmn_ref text(int kind, int64_t n) {
  static const uint32_t cs[5] = { 0x61u, 0xE9u, 0x4E2Du, 0x1F600u, 0u };
  char *buf = (char *)malloc((size_t)n * 4 + 1), *o = buf;
  int64_t i;
  fmn_ref r;
  for (i = 0; i < n; i++) o += fmn_us_put(o, kind < 4 ? cs[kind] + (kind == 0 ? (uint32_t)(i % 26) : (uint32_t)(i % 8)) : cs[(i * i + i / 3) % 4]);
  r = fmn_str_new(buf, (int64_t)(o - buf));
  free(buf);
  return r;
}

/* what holds of every string */
static int sound(fmn_ref s) {
  const fmn_string *t = FMN_STR(s);
  if (t->data[t->len] != 0 || t->units != fmn_str_units_of(t->data, t->len)) return 0;
  if (s->nptr == 0) return t->data == t->bytes;
  return s->nptr == 1 && PARENT(s)->tag == FMN_TAG_STRING && PARENT(s)->nptr == 0 && FMN_STR(PARENT(s))->data == FMN_STR(PARENT(s))->bytes
      && t->data + t->len == FMN_STR(PARENT(s))->data + FMN_STR(PARENT(s))->len && t->len <= FMN_STR(PARENT(s))->len && t->len >= FMN_SV_MIN;
}

/* the byte offset of the index u by a plain scan; *half as fmn_us_at */
static int64_t plain(fmn_ref s, int64_t u, int *half) {
  const unsigned char *d = (const unsigned char *)FMN_STR(s)->data;
  int64_t b = 0;
  while (u > 0) { int w = fmn_us_width(d[b]), k = w == 4 ? 2 : 1; if (k > u) { *half = 1; return b; } u -= k; b += w; }
  *half = 0;
  return b;
}

static void suffixes(void) {
  static const int64_t sizes[] = { 0, 1, 63, 64, 65, 85, 86, 127, 128, 129, 255, 256, 257, 600 };
  int kind, fails = 0;
  size_t k;
  for (kind = 0; kind < 5; kind++) for (k = 0; k < sizeof sizes / sizeof *sizes; k++) {
    fmn_ref s = text(kind, sizes[k]);
    int64_t n = FMN_STR(s)->units, i;
    for (i = 0; i <= n; i++) {
      int half;
      int64_t b = plain(s, i, &half), len = FMN_STR(s)->len - b;
      fmn_ref v = fmn_us_slice(i, n, s);
      NEED(sound(v) && FMN_STR(v)->units == n - i);
      if (half) NEED(v->nptr == 0 && FMN_STR(v)->len == len - 1 && memcmp(FMN_STR(v)->data, "\xEF\xBF\xBD", 3) == 0);
      else {
        NEED(FMN_STR(v)->len == len && memcmp(FMN_STR(v)->data, FMN_STR(s)->data + b, (size_t)len) == 0);
        NEED(v->nptr == (len >= FMN_SV_MIN) && (v->nptr == 0 || PARENT(v) == s));
        NEED(v->nptr == 0 || FMN_STR(v)->data == FMN_STR(s)->data + b);
      }
      if (v->nptr != 0) {                                  /* a view of a view, and slices with an end of a view */
        int64_t m = FMN_STR(v)->units, j = m / 3, e = m - 5;
        int h1, h2;
        int64_t bj = plain(v, j, &h1), be = plain(v, e, &h2);
        fmn_ref w = fmn_us_slice(j, m, v), x = fmn_us_slice(j, e, v);
        NEED(sound(w) && FMN_STR(w)->units == m - j && (w->nptr == 0 || PARENT(w) == s));
        NEED(h1 || (FMN_STR(w)->len == FMN_STR(v)->len - bj && memcmp(FMN_STR(w)->data, FMN_STR(v)->data + bj, (size_t)FMN_STR(w)->len) == 0));
        NEED(sound(x) && x->nptr == 0 && FMN_STR(x)->units == e - j && (h1 || h2 || (FMN_STR(x)->len == be - bj && memcmp(FMN_STR(x)->data, FMN_STR(v)->data + bj, (size_t)(be - bj)) == 0)));
        fmn_drop(w); fmn_drop(x);
      }
      fmn_drop(v);
    }
    fmn_drop(s);
  }
  ok("every suffix: text, NUL, length, units, view from 256 bytes on, the parent owns its text", fails == 0);
}

static void release(void) {
  size_t live;
  int fails = 0;
  fmn_ref s, v, w, v2;
  fmn_us_release();
  live = fmn_live_objects;
  s = text(0, 1000); v = fmn_us_slice(10, 1000, s);
  NEED(s->rc == 2 && v->rc == 1);
  fmn_drop(s); NEED(fmn_live_objects == live + 2 && sound(v) && FMN_STR(v)->data[0] == 'a' + 10);
  fmn_drop(v); NEED(fmn_live_objects == live);                                                         /* the string, then the view */
  s = text(0, 1000); v = fmn_us_slice(10, 1000, s);
  fmn_drop(v); NEED(s->rc == 1 && fmn_live_objects == live + 1 && sound(s));
  fmn_drop(s); NEED(fmn_live_objects == live);                                                         /* the view, then the string */
  s = text(0, 1000); v = fmn_us_slice(10, 1000, s); w = fmn_us_slice(10, 990, v); v2 = fmn_us_slice(26, 990, v);
  NEED(s->rc == 4 && PARENT(w) == s && PARENT(v2) == s && v->rc == 1);
  fmn_drop(s); fmn_drop(v); NEED(sound(w) && sound(v2) && FMN_STR(w)->data[0] == 'a' + 20 && PARENT(w)->rc == 2);
  fmn_drop(w); fmn_drop(v2); NEED(fmn_live_objects == live);                                           /* a view of a view outlives both */
  { fmn_us_cell *c;                                                                                   /* a view below a cell: the generic drop */
    s = text(1, 1000); v = fmn_us_slice(3, 1000, s);
    c = (fmn_us_cell *)fmn_us_cons_cell(v, fmn_us_cons_cell(s, fmn_nil()));
    fmn_drop(&c->h); fmn_us_release(); NEED(fmn_live_objects == live); }
  ok("release in both orders, a view of a view, below a list", fails == 0);
}

static struct { fmn_hdr h; int64_t len; int64_t units; char *data; char bytes[301]; } lit = { { FMN_IMMORTAL, FMN_TAG_STRING, 0, 0 }, 300, 300, lit.bytes, "" };
static void literal(void) {
  fmn_ref l = (fmn_ref)&lit, v, r = NULL;
  uint32_t c, rc;
  int fails = 0;
  memset(lit.bytes, 'x', 300);
  rc = l->rc;
  v = fmn_us_slice(5, 300, l);
  NEED(sound(v) && PARENT(v) == l && l->rc == rc + 1);
  NEED(fmn_us_uncons(v, &c, &r) && sound(r) && PARENT(r) == l && l->rc == rc + 2);
  fmn_drop(v); fmn_drop(r);
  NEED(l->rc == rc);
  ok("a literal as the parent", fails == 0);
}

static void functions(void) {
  int kind, fails = 0;
  for (kind = 0; kind < 5; kind++) {
    fmn_ref s = text(kind, 700), v = fmn_us_slice(200, FMN_STR(s)->units, s), c = fmn_str_new(FMN_STR(v)->data, FMN_STR(v)->len), a, b, p;
    NEED(v->nptr == 1 && c->nptr == 0 && fmn_str_eq(v, c) && fmn_str_eq(c, v) && fmn_str_cmp(v, c) == 0);
    NEED(strlen(FMN_STR(v)->data) == (size_t)FMN_STR(v)->len);
    a = fmn_str_append(v, v); b = fmn_str_append(c, c); NEED(sound(a) && fmn_str_eq(a, b)); fmn_drop(a); fmn_drop(b);
    a = fmn_us_cons(0x1F600u, v); b = fmn_us_cons(0x1F600u, c); NEED(sound(a) && fmn_str_eq(a, b)); fmn_drop(a); fmn_drop(b);
    a = fmn_us_reverse(v); b = fmn_us_reverse(c); NEED(sound(a) && fmn_str_eq(a, b)); fmn_drop(a); fmn_drop(b);
    a = fmn_us_slice(-300, FMN_STR(v)->units, v); b = fmn_us_slice(-300, FMN_STR(c)->units, c);          /* String.right 300 */
    NEED(sound(a) && fmn_str_eq(a, b) && (a->nptr == 0 || PARENT(a) == s)); fmn_drop(a); fmn_drop(b);
    p = fmn_str_new("", 0); a = fmn_str_append(v, p); b = fmn_str_append(p, v);                        /* s ++ "" is a copy (STR-3.md, limit 3) */
    NEED(a->nptr == 0 && b->nptr == 0 && sound(a) && sound(b) && fmn_str_eq(a, v) && fmn_str_eq(b, v)); fmn_drop(a); fmn_drop(b);
    a = fmn_str_append(s, p); NEED(a != s && sound(a) && fmn_str_eq(a, s)); fmn_drop(a); fmn_drop(p);
    p = fmn_str_new(" \t\n\xC2\xA0\xE3\x80\x80", 8); a = fmn_str_append(p, v); b = fmn_us_trim_left(a);   /* white space of one to three bytes */
    NEED(b->nptr == 1 && PARENT(b) == a && sound(b) && fmn_str_eq(b, v)); fmn_drop(a);
    a = fmn_us_trim(b); NEED(a->nptr == 1 && PARENT(a) == PARENT(b) && sound(a) && fmn_str_eq(a, v)); fmn_drop(a); fmn_drop(b); fmn_drop(p);
    fmn_drop(s); fmn_drop(v); fmn_drop(c);
  }
  ok("==, compare, append, cons, reverse, right, trim of views", fails == 0);
}

/* trim and trimRight: the same text as a copy made by hand, and a view exactly when nothing is cut at the right and 256 bytes are left */
static void trims(void) {
  static const char ws[] = " \t\n\xC2\xA0\xE3\x80\x80\xEF\xBB\xBF";                         /* six characters of one to three bytes */
  fmn_ref w = fmn_str_new(ws, (int64_t)sizeof ws - 1), e = fmn_str_new("", 0), all = fmn_dup(e), l = (fmn_ref)&lit, a, b;
  uint32_t rc = l->rc;
  int kind, i, fails = 0;
  for (i = 0; i < 100; i++) { a = fmn_str_append(all, w); fmn_drop(all); all = a; }
  for (kind = 0; kind < 5; kind++) for (i = 0; i < 8; i++) {                                     /* i: white space at the left, at the right; a view */
    fmn_ref s = text(kind, 400), in = fmn_str_append(s, all), mid = fmn_str_append(in, s), x, y, z;   /* white space inside stays */
    if (i & 1) x = fmn_str_append(w, mid); else x = fmn_dup(mid);
    if (i & 2) y = fmn_str_append(x, w); else y = fmn_dup(x);
    if (i & 4) { z = fmn_str_append(s, y); b = fmn_us_slice(FMN_STR(s)->units, FMN_STR(z)->units, z); fmn_drop(z); NEED(b->nptr == 1); } else b = fmn_dup(y);
    a = fmn_us_trim(b);
    NEED(sound(a) && fmn_str_eq(a, mid) && a->nptr == ((i & 2) ? 0 : 1) && (a->nptr == 0 || PARENT(a) == (b->nptr ? PARENT(b) : b))); fmn_drop(a);
    a = fmn_us_trim_right(b);
    NEED(sound(a) && fmn_str_eq(a, x) && a->nptr == ((i & 2) ? 0 : 1) && (a->nptr == 0 || FMN_STR(a)->data == FMN_STR(b)->data)); fmn_drop(a);
    fmn_drop(b); fmn_drop(y); fmn_drop(x); fmn_drop(mid); fmn_drop(in); fmn_drop(s);
  }
  a = fmn_us_trim(all); NEED(sound(a) && fmn_str_eq(a, e)); fmn_drop(a);                          /* white space only, and nothing at all */
  a = fmn_us_trim_left(all); NEED(sound(a) && fmn_str_eq(a, e)); fmn_drop(a);
  a = fmn_us_trim_right(all); NEED(sound(a) && fmn_str_eq(a, e)); fmn_drop(a);
  a = fmn_us_trim(e); NEED(sound(a) && fmn_str_eq(a, e)); fmn_drop(a);
  a = fmn_us_trim_right(e); NEED(sound(a) && fmn_str_eq(a, e)); fmn_drop(a);
  a = fmn_us_trim(w); NEED(sound(a) && fmn_str_eq(a, e)); fmn_drop(a);
  memset(lit.bytes, 'x', 300); lit.bytes[0] = ' ';                                                /* a literal: the count comes back */
  a = fmn_us_trim(l); NEED(a->nptr == 1 && sound(a) && PARENT(a) == l && FMN_STR(a)->len == 299 && l->rc == rc + 1); fmn_drop(a);
  a = fmn_us_trim_right(l); NEED(a->nptr == 1 && sound(a) && PARENT(a) == l && FMN_STR(a)->len == 300); fmn_drop(a);
  lit.bytes[299] = '\n'; a = fmn_us_trim(l); NEED(a->nptr == 0 && sound(a) && FMN_STR(a)->len == 298); fmn_drop(a);
  memset(lit.bytes, 'x', 300); NEED(l->rc == rc);
  fmn_drop(w); fmn_drop(e); fmn_drop(all);
  ok("trim and trimRight: a view when nothing is cut at the right, white space only, empty, literals", fails == 0);
}

static void cache(void) {
  int kind, fails = 0;
  for (kind = 1; kind < 5; kind++) {
    fmn_ref s = text(kind, 900), v;
    int64_t n = FMN_STR(s)->units, i, j;
    int h1, h2;
    uint64_t r = 12345;
    for (i = 0; i < n; i += 1) {                        /* dropLeft i s, then an index near its start, a random one, one near its end */
      fmn_ref t = fmn_us_slice(i, n, s);
      if (t->nptr != 0) {
        for (j = 0; j < 3; j++) {
          int64_t u = j == 0 ? 2 : j == 1 ? (int64_t)((r = r * 6364136223846793005u + 1442695040888963407u) >> 33) % FMN_STR(t)->units : FMN_STR(t)->units - 3;
          NEED(fmn_us_at(t, u, &h1) == plain(t, u, &h2) && h1 == h2);
          NEED(fmn_us_cs == s);                         /* the parent, and it stays */
        }
        NEED(s->rc == 3);                               /* ours, the view's, the cache's */
      }
      fmn_drop(t);
    }
    NEED(s->rc == 2);
    v = fmn_us_slice(kind == 3 ? 100 : 101, n, s);
    if (v->nptr != 0) {
      fmn_us_release();
      for (i = 0; i <= FMN_STR(v)->units; i++) NEED(fmn_us_at(v, i, &h1) == plain(v, i, &h2) && h1 == h2);
      for (i = FMN_STR(v)->units; i >= 0; i--) NEED(fmn_us_at(v, i, &h1) == plain(v, i, &h2) && h1 == h2);
      fmn_us_at(s, 50, &h1);                            /* the cache before the start of the view */
      NEED(fmn_us_at(v, 7, &h1) == plain(v, 7, &h2) && h1 == h2);
    }
    fmn_drop(s); fmn_drop(v);
  }
  fmn_us_release();
  ok("the position cache on views: right offsets, keyed by the parent", fails == 0);
}

/* the walk of `case String.uncons s of Just ( _, rest ) -> walk rest`: s is given up, so each rest is the last holder of its text */
static void copy_rule(void) {
  int kind, fails = 0;
  for (kind = 0; kind < 5; kind++) {
    fmn_ref s = text(kind, 20000), rest = NULL, keep, v;
    int64_t whole = FMN_STR(s)->len, copied = 0, steps = 0;
    uint32_t c;
    int h;
    fmn_us_at(s, 10000, &h);                            /* the cache holds it too (not for ASCII) */
    keep = NULL;
    while (fmn_us_uncons(s, &c, &rest)) {
      NEED(sound(rest));
      if (rest->nptr == 0 && FMN_STR(rest)->len >= FMN_SV_MIN) { copied += FMN_STR(rest)->len; NEED(fmn_us_cs == NULL || fmn_us_cs != (s->nptr != 0 ? PARENT(s) : s)); }
      if (rest->nptr != 0) NEED(FMN_STR(PARENT(rest))->len <= 4 * FMN_STR(rest)->len + 16);      /* never much more alive than four times the rest */
      fmn_drop(s); s = rest; steps++;
    }
    fmn_drop(s);
    NEED(steps == 20000 && copied > 0 && copied <= whole / 3);
    s = text(kind, 20000); keep = fmn_dup(s); copied = 0;                                        /* somebody else holds the text: no copy */
    while (fmn_us_uncons(s, &c, &rest)) { NEED(rest->nptr == 1 || FMN_STR(rest)->len < FMN_SV_MIN); fmn_drop(s); s = rest; }
    fmn_drop(s); NEED(fmn_us_cs == keep || keep->rc == 1); fmn_drop(keep);
    s = text(kind, 20000); copied = 0;                                                           /* the rest thrown away, on with dropLeft */
    for (;;) {
      int64_t n = FMN_STR(s)->units, k;
      if (!fmn_us_uncons(s, &c, &rest)) break;
      if (rest->nptr == 0 && FMN_STR(rest)->len >= FMN_SV_MIN) copied += FMN_STR(rest)->len;
      fmn_drop(rest);
      k = c >= 0x10000u ? 2 : 1;
      v = fmn_us_slice(k, n, s); NEED(sound(v)); fmn_drop(s); s = v;
    }
    fmn_drop(s);
    NEED(copied > 0 && copied <= whole);
  }
  fmn_us_release();
  ok("the copy rule: at most four times the rest is kept, a shared text is not copied, the copies are bounded", fails == 0);
}

int main(void) {
  suffixes(); release(); literal(); functions(); trims(); cache(); copy_rule();
  ok("nothing live", fmn_live_objects == 0);
#ifdef FMN_DROP_ALL
  {
    fmn_ref s = text(2, 500), v = fmn_us_slice(40, FMN_STR(s)->units, s), w = fmn_us_slice(1, FMN_STR(v)->units, v), l = fmn_us_slice(5, 300, (fmn_ref)&lit), t = fmn_str_new("ab", 2);
    char *d = FMN_STR(v)->data;
    fmn_ref p = PARENT(w);
#ifdef _WIN32
    if (freopen("NUL", "w", stderr) == NULL) return 2;              /* the reports hold addresses; Windows has no /dev/null */
#else
    if (freopen("/dev/null", "w", stderr) == NULL) return 2;        /* the reports hold addresses */
#endif
    ok("FMN_DROP_ALL: views are sound, with a string and a literal as the parent", v->nptr == 1 && w->nptr == 1 && l->nptr == 1 && fmn_check_object(v) == 0 && fmn_check_object(w) == 0 && fmn_check_object(l) == 0);
    FMN_STR(v)->data--; ok("FMN_DROP_ALL: a view that starts elsewhere", fmn_check_object(v) != 0); FMN_STR(v)->data = d;
    FMN_STRVIEW(w)->parent = v; ok("FMN_DROP_ALL: a view as the parent", fmn_check_object(w) != 0);
    FMN_STRVIEW(w)->parent = (fmn_ref)(void *)(uintptr_t)16; ok("FMN_DROP_ALL: no object as the parent", fmn_check_object(w) != 0); FMN_STRVIEW(w)->parent = p;
    FMN_STR(t)->data = FMN_STR(s)->data; ok("FMN_DROP_ALL: a string that points elsewhere", fmn_check_object(t) != 0); FMN_STR(t)->data = FMN_STR(t)->bytes;
  }
#endif
  if (fmn_shutdown() != 0) { printf("FAIL fmn_shutdown\n"); bad = 1; }
#ifndef FMN_NO_POOL
  fmn_pool_release();
#endif
  return bad;
}
