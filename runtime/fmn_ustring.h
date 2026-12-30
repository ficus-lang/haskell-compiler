/* String functions on UTF-8 text (decisions L8, L13): length, slice, cons, join, words, toUpper, toLower, map, foldl, foldr. Positions
   and lengths count UTF-16 units as Elm does (STR-2, which reverses L11 and L22): a character above U+FFFF is two. The functions that
   take a Char see whole characters. Strings are always valid UTF-8 (the heap object of fmn_base.h). Needs the
   closure runtime (fmn_word) and fmn_case.h, emitted only into programs that use one of the fmn_us_ functions. */

typedef struct FMN_ALIAS fmn_us_cell { fmn_hdr h; fmn_ref f0; fmn_ref f1; } fmn_us_cell;   /* a cons cell of a List String */

static uint32_t fmn_us_get(const unsigned char **p) {
  const unsigned char *s = *p;
  uint32_t c = *s++;
  if (c < 0x80u) { }
  else if (c < 0xE0u) { c = ((c & 0x1Fu) << 6) | (s[0] & 0x3Fu); s += 1; }
  else if (c < 0xF0u) { c = ((c & 0x0Fu) << 12) | ((uint32_t)(s[0] & 0x3Fu) << 6) | (s[1] & 0x3Fu); s += 2; }
  else { c = ((c & 0x07u) << 18) | ((uint32_t)(s[0] & 0x3Fu) << 12) | ((uint32_t)(s[1] & 0x3Fu) << 6) | (s[2] & 0x3Fu); s += 3; }
  *p = s;
  return c;
}

/* the code point that ends just before *p (p moves back to its first byte) */
static uint32_t fmn_us_prev(const unsigned char *start, const unsigned char **p) {
  const unsigned char *s = *p;
  const unsigned char *q;
  uint32_t c;
  do { s--; } while (s > start && (*s & 0xC0u) == 0x80u);
  q = s;
  c = fmn_us_get(&q);
  *p = s;
  return c;
}

static int fmn_us_put(char *o, uint32_t c) {
  if (c < 0x80u) { o[0] = (char)c; return 1; }
  if (c < 0x800u) { o[0] = (char)(0xC0u | (c >> 6)); o[1] = (char)(0x80u | (c & 0x3Fu)); return 2; }
  if (c < 0x10000u) { o[0] = (char)(0xE0u | (c >> 12)); o[1] = (char)(0x80u | ((c >> 6) & 0x3Fu)); o[2] = (char)(0x80u | (c & 0x3Fu)); return 3; }
  o[0] = (char)(0xF0u | (c >> 18)); o[1] = (char)(0x80u | ((c >> 12) & 0x3Fu)); o[2] = (char)(0x80u | ((c >> 6) & 0x3Fu)); o[3] = (char)(0x80u | (c & 0x3Fu));
  return 4;
}

static int64_t fmn_us_length(fmn_ref s) { return FMN_STR(s)->units; }   /* cached in the header */

/* ---- index in UTF-16 units to byte offset (FIX2 step 3, STR-2) ----
   An ASCII string (byte length == length in units, known from its header: both are computed once, when the string is made) has
   offset == index. For another string a one entry cache (the last string with an index and its byte offset) lets a left to
   right scan stay linear, and a seek starts at the nearest of the start, the cached position and the end (a scan backwards over
   the continuation bytes), so a restart from zero costs no more than the plain scan and usually much less.
   An index inside a character: a character above U+FFFF has two units and no byte offset between them. fmn_us_at then answers the offset
   of its first byte and sets *half. The cache never holds such an index: it keeps the boundary before the character (the index less
   one), so every seek starts at a boundary and the next index of a scan is still one step away.
   STR-3: the cached string is always one that owns its text: the parent of a view, with index and offset counted in the parent. A view is
   a suffix, so its index 0 is parent.units - view.units and its first byte parent.len - view.len: a loop that makes a new view at each
   step keeps the cache.
   In a counted program the cache holds a count on its string (a string freed and another allocated at the same address must not be
   mistaken for the cached one); fmn_us_release gives it back at the end of the program (test builds). */
#define FMN_US_CACHE 1                     /* STR-4: fmn_strgrow.h asks whether there is a cache */
#ifndef FMN_MT
static fmn_ref fmn_us_cs;                 /* the string of the cache, never a view */
static int64_t fmn_us_ci, fmn_us_cb;      /* an index in UTF-16 units of it and its byte offset, at a character boundary */

static void fmn_us_use(fmn_ref s) {           /* s owns its text (STR-3) */
  if (s != fmn_us_cs) {
#ifdef FMN_RC
    fmn_dup(s);
    if (fmn_us_cs != NULL) fmn_drop(fmn_us_cs);
#endif
    fmn_us_cs = s; fmn_us_ci = 0; fmn_us_cb = 0;
  }
}
static void fmn_us_release(void) {
#ifdef FMN_RC
  if (fmn_us_cs != NULL) { fmn_drop(fmn_us_cs); fmn_us_cs = NULL; }
#endif
}
#else
#include "fmn_mt_ustring.h"
#endif

/* the bytes of the character that starts with the byte c */
static int fmn_us_width(unsigned char c) { return c < 0x80u ? 1 : c < 0xE0u ? 2 : c < 0xF0u ? 3 : 4; }

/* the byte offset of the index u of s, 0 <= u <= its length (the byte length for u == length); clamped outside. *half is 1 when u is
   between the two units of a character: the offset is then the one of its first byte, and the character has four bytes */
static int64_t fmn_us_at(fmn_ref s, int64_t u, int *half) {
  const unsigned char *d = (const unsigned char *)FMN_STR(s)->data;
  int64_t n = FMN_STR(s)->units, len = FMN_STR(s)->len, i = 0, b = 0, dc, i0 = 0, b0 = 0;
  int cached;
  *half = 0;
  if (u <= 0) return 0;
  if (u >= n) return len;
  if (n == len) return u;                           /* ASCII */
  cached = len > 48;                                /* a short string: a plain scan is cheaper than the cache (no count to take) */
  if (cached) {
    int64_t ci;
    if (s->nptr != 0) { s = FMN_STRVIEW(s)->parent; i0 = FMN_STR(s)->units - n; b0 = FMN_STR(s)->len - len; }     /* where the view starts in it */
    fmn_us_use(s);
    ci = fmn_us_ci - i0;                            /* negative: before the view; then the start is nearer */
    dc = u > ci ? u - ci : ci - u;
    if (u <= dc && u <= n - u) { }                                        /* the start is the nearest */
    else if (n - u < dc) { i = n; b = len; }                              /* the end is the nearest */
    else { i = ci; b = fmn_us_cb - b0; }
  }
  while (i < u) { int w = fmn_us_width(d[b]); b += w; i += w == 4 ? 2 : 1; }
  while (i > u) { do b--; while ((d[b] & 0xC0u) == 0x80u); i -= d[b] >= 0xF0u ? 2 : 1; }
  *half = i < u;                                    /* both scans end at u, or one unit before it at the character it cuts */
  if (cached) { fmn_us_ci = i + i0; fmn_us_cb = b + b0; }
  return b;
}

/* JavaScript's slice rule on indices in UTF-16 units: negative indices count from the end, both are clamped. An end that cuts a
   character gives U+FFFD for its half (a string stays valid UTF-8): one unit as the half was, so the length is to - from as in Elm.
   STR-3: a slice to the end of s that starts at a character is a suffix: a view when it is long enough (fmn_strview.h) */
static fmn_ref fmn_us_slice(int64_t from, int64_t to, fmn_ref s) {
  int64_t n = fmn_us_length(s), bf, bt, k;
  int hf, ht;
  fmn_string *r;
  char *o;
  if (from < 0) { from += n; if (from < 0) from = 0; } else if (from > n) from = n;
  if (to < 0) { to += n; if (to < 0) to = 0; } else if (to > n) to = n;
  if (from >= to) return fmn_str_new("", 0);
  if (n == FMN_STR(s)->len)                         /* ASCII */
    return to == n ? fmn_sv_suffix(s, from, to - from) : fmn_str_new_units(FMN_STR(s)->data + from, to - from, to - from);
  bf = fmn_us_at(s, from, &hf);
  if (to == n && !hf) return fmn_sv_suffix(s, bf, to - from);
  bt = fmn_us_at(s, to, &ht);
  if (!hf && !ht) return fmn_str_new_units(FMN_STR(s)->data + bf, bt - bf, to - from);     /* the count is known: not counted again (STR-1) */
  if (hf) bf += 4;                                  /* the whole characters are bf to bt (none: bf == bt) */
  k = bt - bf + (hf ? 3 : 0) + (ht ? 3 : 0);
  r = fmn_str_alloc_sum(k);
  r->units = to - from;
  o = r->data;
  if (hf) { memcpy(o, "\xEF\xBF\xBD", 3); o += 3; }
  memcpy(o, FMN_STR(s)->data + bf, (size_t)(bt - bf)); o += bt - bf;
  if (ht) memcpy(o, "\xEF\xBF\xBD", 3);
  return &r->h;
}

static fmn_ref fmn_us_cons(uint32_t c, fmn_ref s) {
  char buf[4];
  int k = fmn_us_put(buf, c);
  int64_t len = FMN_STR(s)->len;
  fmn_string *r = fmn_str_alloc(len + k);
  r->units = FMN_STR(s)->units + (c >= 0x10000u ? 2 : 1);
  memcpy(r->data, buf, (size_t)k);
  memcpy(r->data + k, FMN_STR(s)->data, (size_t)len);
  return &r->h;
}

static fmn_ref fmn_us_join(fmn_ref sep, fmn_ref list) {
  int64_t total = 0, count = 0, sl = FMN_STR(sep)->len;
  fmn_ref p;
  fmn_string *r;
  char *o;
  for (p = list; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) { total += FMN_STR(((fmn_us_cell *)p)->f0)->len; count++; }
  if (count > 1) total += sl * (count - 1);
  r = fmn_str_alloc_sum(total);
  o = r->data;
  for (p = list; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) {
    fmn_ref x = ((fmn_us_cell *)p)->f0;
    memcpy(o, FMN_STR(x)->data, (size_t)FMN_STR(x)->len); o += FMN_STR(x)->len;
    if (((fmn_us_cell *)p)->f1->tag != 0u) { memcpy(o, FMN_STR(sep)->data, (size_t)sl); o += sl; }
  }
  r->units = fmn_str_units_of(r->data, total);
  return &r->h;
}

/* JavaScript's \s (and the white space that trim removes): the 25 code points of decision L13 */
static int fmn_us_ws(uint32_t c) {
  return c == 9u || c == 10u || c == 11u || c == 12u || c == 13u || c == 32u || c == 0xA0u || c == 0x1680u
      || (c >= 0x2000u && c <= 0x200Au) || c == 0x2028u || c == 0x2029u || c == 0x202Fu || c == 0x205Fu || c == 0x3000u || c == 0xFEFFu;
}

static fmn_ref fmn_us_cons_cell(fmn_ref head, fmn_ref tail) {
  fmn_us_cell *c = (fmn_us_cell *)fmn_alloc(sizeof(fmn_us_cell), 1u, 2);
  c->f0 = head; c->f1 = tail;
  return &c->h;
}

/* Elm's `words`: str.trim().split(/\s+/g), so words "" and words "  " are [""] (decision L13) */
static fmn_ref fmn_us_words(fmn_ref s) {
  const unsigned char *d = (const unsigned char *)FMN_STR(s)->data, *end = d + FMN_STR(s)->len, *p = d, *q, *a, *b;
  fmn_ref list = fmn_nil();
  int64_t n = 0, i = 0;
  const unsigned char **starts, **ends;
  uint32_t c;
  /* trim */
  for (;;) { q = p; if (p >= end) break; c = fmn_us_get(&q); if (!fmn_us_ws(c)) break; p = q; }
  a = p;
  b = end;
  for (;;) { q = b; if (b <= a) break; c = fmn_us_prev(a, &q); if (!fmn_us_ws(c)) break; b = q; }
  if (b <= a) return fmn_us_cons_cell(fmn_str_new("", 0), list);
  /* count the words, then collect them */
  for (p = a; p < b; ) {
    q = p; c = fmn_us_get(&q);
    if (fmn_us_ws(c)) { p = q; continue; }
    n++;
    while (p < b) { q = p; c = fmn_us_get(&q); if (fmn_us_ws(c)) break; p = q; }
  }
  starts = (const unsigned char **)malloc(fmn_size(n, sizeof(*starts), 0));
  ends = (const unsigned char **)malloc(fmn_size(n, sizeof(*ends), 0));
  if (starts == NULL || ends == NULL) fmn_oom();
  for (p = a; p < b; ) {
    q = p; c = fmn_us_get(&q);
    if (fmn_us_ws(c)) { p = q; continue; }
    starts[i] = p;
    while (p < b) { q = p; c = fmn_us_get(&q); if (fmn_us_ws(c)) break; p = q; }
    ends[i] = p; i++;
  }
  for (i = n - 1; i >= 0; i--) list = fmn_us_cons_cell(fmn_str_new((const char *)starts[i], (int64_t)(ends[i] - starts[i])), list);
  free(starts); free(ends);
  return list;
}

static const fmn_case_map *fmn_us_find(const fmn_case_map *tab, int64_t n, uint32_t c) {
  int64_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    if (tab[mid].cp == c) return &tab[mid];
    if (tab[mid].cp < c) lo = mid + 1; else hi = mid - 1;
  }
  return NULL;
}

static int fmn_us_in(const fmn_case_range *tab, int64_t n, uint32_t c) {
  int64_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    if (c < tab[mid].lo) hi = mid - 1; else if (c > tab[mid].hi) lo = mid + 1; else return 1;
  }
  return 0;
}

/* Final_Sigma: the sigma at q (just before the code point after it) follows a cased letter (case ignorable code
   points skipped) and no cased letter follows it (same skipping) */
static int fmn_us_final_sigma(const unsigned char *start, const unsigned char *at, const unsigned char *after, const unsigned char *end) {
  const unsigned char *p = at;
  int before = 0, later = 0;
  while (p > start) {
    uint32_t c = fmn_us_prev(start, &p);
    if (fmn_us_in(fmn_ignorable_tab, FMN_IGNORABLE_TAB_N, c)) continue;
    before = fmn_us_in(fmn_cased_tab, FMN_CASED_TAB_N, c);
    break;
  }
  p = after;
  while (p < end) {
    uint32_t c = fmn_us_get(&p);
    if (fmn_us_in(fmn_ignorable_tab, FMN_IGNORABLE_TAB_N, c)) continue;
    later = fmn_us_in(fmn_cased_tab, FMN_CASED_TAB_N, c);
    break;
  }
  return before && !later;
}

static fmn_ref fmn_us_case(fmn_ref s, int upper) {
  const unsigned char *d = (const unsigned char *)FMN_STR(s)->data, *end = d + FMN_STR(s)->len, *p = d;
  char *buf = (char *)malloc(fmn_size(FMN_STR(s)->len, 3u, 4u)), *o = buf;
  fmn_ref r;
  if (buf == NULL) fmn_oom();
  while (p < end) {
    const unsigned char *at = p;
    uint32_t c = fmn_us_get(&p);
    const fmn_case_map *m;
    if (c < 0x80u) {
      if (upper) o[0] = (char)((c >= 'a' && c <= 'z') ? c - 32u : c); else o[0] = (char)((c >= 'A' && c <= 'Z') ? c + 32u : c);
      o++;
      continue;
    }
    if (!upper && c == 0x3A3u) {
      o += fmn_us_put(o, fmn_us_final_sigma(d, at, p, end) ? 0x3C2u : 0x3C3u);
      continue;
    }
    m = upper ? fmn_us_find(fmn_upper_tab, FMN_UPPER_TAB_N, c) : fmn_us_find(fmn_lower_tab, FMN_LOWER_TAB_N, c);
    if (m == NULL) o += fmn_us_put(o, c);
    else { int k; for (k = 0; k < m->n; k++) o += fmn_us_put(o, m->to[k]); }
  }
  r = fmn_str_new(buf, (int64_t)(o - buf));
  free(buf);
  return r;
}
static fmn_ref fmn_us_upper(fmn_ref s) { return fmn_us_case(s, 1); }
static fmn_ref fmn_us_lower(fmn_ref s) { return fmn_us_case(s, 0); }

/* map: f is Char -> Char. RT-PERF1: a text of ASCII bytes (its length in units equals its length in bytes, known from the header) is mapped
   byte by byte into a string of the same size, as long as every result is ASCII; the first result that is not sends the rest through
   the general loop, which starts after the characters already mapped (f runs once for each character, in order: it may print with
   Debug.log). FMN_US_MAP_BODY is the body of both functions; CALL applies the function to the code point `ch`. */
#define FMN_US_MAP_BODY(CALL) \
  const unsigned char *p = (const unsigned char *)FMN_STR(s)->data, *end = p + FMN_STR(s)->len; \
  int64_t n = FMN_STR(s)->len, i = 0; \
  uint32_t ch, c = 0; \
  fmn_string *r = NULL; \
  char *buf, *o; \
  fmn_ref res; \
  if (FMN_STR(s)->units == n) { \
    r = fmn_str_alloc(n); \
    for (; i < n; i++) { ch = p[i]; c = (CALL); if (c >= 0x80u) break; r->bytes[i] = (char)c; } \
    if (i == n) { r->units = n; return &r->h; } \
  } \
  buf = (char *)malloc(fmn_size(n, 4u, 4u)); \
  if (buf == NULL) fmn_oom(); \
  o = buf; \
  if (r != NULL) {                                 /* ASCII text, the result at i is c and not ASCII */ \
    memcpy(buf, r->bytes, (size_t)i); o += i; \
    o += fmn_us_put(o, c); \
    for (i++; i < n; i++) { ch = p[i]; o += fmn_us_put(o, (CALL)); } \
    r->len = i; r->units = i; r->bytes[i] = 0;     /* the copy is dropped, but with --no-rc it stays: it must be a well formed string */ \
    FMN_RC_DROP(&r->h); \
  } else { \
    while (p < end) { ch = fmn_us_get(&p); o += fmn_us_put(o, (CALL)); } \
  } \
  res = fmn_str_new(buf, (int64_t)(o - buf)); \
  free(buf); \
  return res;

static fmn_ref fmn_us_map(fmn_ref f, fmn_ref s) {
  FMN_US_MAP_BODY(fmn_ap1(f, 0u, fmn_w_c(ch)).c)
}

/* the same for a known function (the compiler passes the C function of a clone of type Char -> Char without captures: a direct call,
   which the C compiler inlines when it can) */
static inline FMN_ALWAYS_INLINE fmn_ref fmn_us_map_fn(uint32_t (*fn)(uint32_t), fmn_ref s) {
  FMN_US_MAP_BODY(fn(ch))
}

/* foldl and foldr: f is Char -> b -> b, fmask has bit 1 set when b is a reference */
static fmn_word fmn_us_foldl(fmn_ref f, unsigned fmask, fmn_word acc, fmn_ref s) {
  const unsigned char *p = (const unsigned char *)FMN_STR(s)->data, *end = p + FMN_STR(s)->len;
  while (p < end) { uint32_t c = fmn_us_get(&p); acc = fmn_ap2(f, fmask, fmn_w_c(c), acc); }
  return acc;
}

static fmn_word fmn_us_foldr(fmn_ref f, unsigned fmask, fmn_word acc, fmn_ref s) {
  const unsigned char *d = (const unsigned char *)FMN_STR(s)->data, *p = d + FMN_STR(s)->len;
  while (p > d) { uint32_t c = fmn_us_prev(d, &p); acc = fmn_ap2(f, fmask, fmn_w_c(c), acc); }
  return acc;
}

/* Char.toUpper and Char.toLower: the simple one code point mapping (decision L8; Elm's kernel uses the full mapping
   and answers "SS" for the Char ß, which is not a Char) */
static uint32_t fmn_us_cupper(uint32_t c) {
  const fmn_case_map *m;
  if (c < 0x80u) return (c >= 'a' && c <= 'z') ? c - 32u : c;
  m = fmn_us_find(fmn_supper_tab, FMN_SUPPER_TAB_N, c);
  return m == NULL ? c : m->to[0];
}
static uint32_t fmn_us_clower(uint32_t c) {
  const fmn_case_map *m;
  if (c < 0x80u) return (c >= 'A' && c <= 'Z') ? c + 32u : c;
  m = fmn_us_find(fmn_slower_tab, FMN_SLOWER_TAB_N, c);
  return m == NULL ? c : m->to[0];
}

/* String.fromList: the cells of a List Char hold the code point (uint32_t) and the tail */
typedef struct FMN_ALIAS fmn_us_ccell { fmn_hdr h; fmn_ref f1; uint32_t f0; } fmn_us_ccell;   /* a cons cell of a List Char: the reference first */
static fmn_ref fmn_us_from_list(fmn_ref list) {
  int64_t total = 0;
  fmn_ref p;
  char *buf, *o;
  fmn_ref r;
  for (p = list; p->tag != 0u; p = ((fmn_us_ccell *)p)->f1) total += 4;
  buf = (char *)malloc((size_t)total + 1u);
  if (buf == NULL) fmn_oom();
  o = buf;
  for (p = list; p->tag != 0u; p = ((fmn_us_ccell *)p)->f1) o += fmn_us_put(o, ((fmn_us_ccell *)p)->f0);
  r = fmn_str_new(buf, (int64_t)(o - buf));
  free(buf);
  return r;
}

/* ---- searching and splitting (UTF-8 byte comparison is the code point comparison; indexes count UTF-16 units) ---- */

typedef struct FMN_ALIAS fmn_us_icell { fmn_hdr h; fmn_ref f1; int64_t f0; } fmn_us_icell;   /* a cons cell of a List Int */

static const char *fmn_us_memmem(const char *h, int64_t hl, const char *n, int64_t nl, int64_t from) {
  int64_t i;
  if (nl == 0) return from <= hl ? h + from : NULL;
  for (i = from; i + nl <= hl; i++) if (h[i] == n[0] && memcmp(h + i, n, (size_t)nl) == 0) return h + i;
  return NULL;
}

static uint8_t fmn_us_contains(fmn_ref sub, fmn_ref s) {
  return fmn_us_memmem(FMN_STR(s)->data, FMN_STR(s)->len, FMN_STR(sub)->data, FMN_STR(sub)->len, 0) != NULL;
}
static uint8_t fmn_us_starts_with(fmn_ref sub, fmn_ref s) {
  return FMN_STR(sub)->len <= FMN_STR(s)->len && memcmp(FMN_STR(s)->data, FMN_STR(sub)->data, (size_t)FMN_STR(sub)->len) == 0;
}
static uint8_t fmn_us_ends_with(fmn_ref sub, fmn_ref s) {
  int64_t d = FMN_STR(s)->len - FMN_STR(sub)->len;
  return d >= 0 && memcmp(FMN_STR(s)->data + d, FMN_STR(sub)->data, (size_t)FMN_STR(sub)->len) == 0;
}

/* Elm's indexes: the non overlapping matches from the left; no index for an empty pattern. One pass: the index of a match
   continues from the previous one, and an ASCII string needs no conversion (O(length + matches), not O(matches * offset)) */
static fmn_ref fmn_us_indexes(fmn_ref sub, fmn_ref s) {
  int64_t sl = FMN_STR(sub)->len, hl = FMN_STR(s)->len, n = 0, i = 0, k, prev_b = 0, prev_i = 0;
  int ascii = FMN_STR(s)->units == hl;
  int64_t *at;
  fmn_ref list = fmn_nil();
  const char *p;
  if (sl < 1) return list;
  at = (int64_t *)malloc(fmn_size(hl / sl + 1, 2 * sizeof(int64_t), 0));      /* at most hl / sl matches: byte offset and index */
  if (at == NULL) fmn_oom();
  while ((p = fmn_us_memmem(FMN_STR(s)->data, hl, FMN_STR(sub)->data, sl, i)) != NULL) {
    int64_t b = (int64_t)(p - FMN_STR(s)->data);
    prev_i = ascii ? b : prev_i + fmn_str_units_of(FMN_STR(s)->data + prev_b, b - prev_b); prev_b = b;
    at[2 * n] = b; at[2 * n + 1] = prev_i; n++;
    i = b + sl;
  }
  for (k = n - 1; k >= 0; k--) {
    fmn_us_icell *c = (fmn_us_icell *)fmn_alloc(sizeof(fmn_us_icell), 1u, 1);
    c->f0 = at[2 * k + 1]; c->f1 = list; list = &c->h;
  }
  free(at);
  return list;
}

/* a list of the pieces (start, length) of s in order */
static fmn_ref fmn_us_pieces(fmn_ref s, const int64_t *st, const int64_t *ln, int64_t n) {
  fmn_ref list = fmn_nil();
  int64_t i;
  for (i = n - 1; i >= 0; i--) list = fmn_us_cons_cell(fmn_str_new(FMN_STR(s)->data + st[i], ln[i]), list);
  return list;
}

/* String.split: JavaScript's split; an empty separator gives the characters (the empty string gives []; Elm gives units, so
   the two halves of a character above U+FFFF) */
static fmn_ref fmn_us_split(fmn_ref sep, fmn_ref s) {
  int64_t sl = FMN_STR(sep)->len, hl = FMN_STR(s)->len, n = 0, i = 0, cap = hl + 2;
  int64_t *st = (int64_t *)malloc(fmn_size(cap, sizeof(int64_t), 0)), *ln = (int64_t *)malloc(fmn_size(cap, sizeof(int64_t), 0));
  fmn_ref r;
  if (st == NULL || ln == NULL) fmn_oom();
  if (sl == 0) {
    while (i < hl) { int64_t b = i + 1; while (b < hl && ((unsigned char)FMN_STR(s)->data[b] & 0xC0u) == 0x80u) b++; st[n] = i; ln[n] = b - i; n++; i = b; }
  } else {
    int64_t from = 0;
    const char *p;
    while ((p = fmn_us_memmem(FMN_STR(s)->data, hl, FMN_STR(sep)->data, sl, from)) != NULL) {
      int64_t at = (int64_t)(p - FMN_STR(s)->data);
      st[n] = from; ln[n] = at - from; n++; from = at + sl;
    }
    st[n] = from; ln[n] = hl - from; n++;
  }
  r = fmn_us_pieces(s, st, ln, n);
  free(st); free(ln);
  return r;
}

/* String.lines: split at \r\n, \r or \n */
static fmn_ref fmn_us_lines(fmn_ref s) {
  int64_t hl = FMN_STR(s)->len, n = 0, i, from = 0;
  int64_t *st = (int64_t *)malloc(fmn_size(hl + 2, sizeof(int64_t), 0)), *ln = (int64_t *)malloc(fmn_size(hl + 2, sizeof(int64_t), 0));
  const char *d = FMN_STR(s)->data;
  fmn_ref r;
  if (st == NULL || ln == NULL) fmn_oom();
  for (i = 0; i < hl; i++) {
    if (d[i] == '\n' || d[i] == '\r') {
      st[n] = from; ln[n] = i - from; n++;
      if (d[i] == '\r' && i + 1 < hl && d[i + 1] == '\n') i++;
      from = i + 1;
    }
  }
  st[n] = from; ln[n] = hl - from; n++;
  r = fmn_us_pieces(s, st, ln, n);
  free(st); free(ln);
  return r;
}

static fmn_ref fmn_us_reverse(fmn_ref s) {
  int64_t hl = FMN_STR(s)->len, i = hl, o = 0;
  fmn_string *r = fmn_str_alloc(hl);
  char *rd = r->bytes;
  if (FMN_STR(s)->units == hl) {                  /* RT-PERF1: ASCII text, every byte is a character: 8 bytes at a time, then the rest */
    const char *d = FMN_STR(s)->data;
    for (i = 0; i + 8 <= hl; i += 8) {
      uint64_t w;
      memcpy(&w, d + hl - 8 - i, 8);               /* a reversal of the value's bytes is one of the memory bytes on either byte order */
      w = ((w & UINT64_C(0x00000000000000FF)) << 56) | ((w & UINT64_C(0x000000000000FF00)) << 40) | ((w & UINT64_C(0x0000000000FF0000)) << 24)
        | ((w & UINT64_C(0x00000000FF000000)) << 8) | ((w >> 8) & UINT64_C(0x00000000FF000000)) | ((w >> 24) & UINT64_C(0x0000000000FF0000))
        | ((w >> 40) & UINT64_C(0x000000000000FF00)) | (w >> 56);
      memcpy(rd + i, &w, 8);
    }
    for (; i < hl; i++) rd[i] = d[hl - 1 - i];
    r->units = hl;
    return &r->h;
  }
  while (i > 0) {
    int64_t b = i - 1, k;
    while (b > 0 && ((unsigned char)FMN_STR(s)->data[b] & 0xC0u) == 0x80u) b--;
    for (k = b; k < i; k++) rd[o++] = FMN_STR(s)->data[k];
    i = b;
  }
  r->units = FMN_STR(s)->units;
  return &r->h;
}

/* trim (both, left, right): JavaScript's white space */
static fmn_ref fmn_us_trim_gen(fmn_ref s, int left, int right) {
  const unsigned char *d = (const unsigned char *)FMN_STR(s)->data, *end = d + FMN_STR(s)->len, *a = d, *b = end, *q;
  uint32_t c;
  int64_t cut = 0;                                  /* the white space at the left: one unit each, none is above U+FFFF */
  if (left) for (;;) { q = a; if (a >= end) break; c = fmn_us_get(&q); if (!fmn_us_ws(c)) break; a = q; cut++; }
  if (right) for (;;) { q = b; if (b <= a) break; c = fmn_us_prev(a, &q); if (!fmn_us_ws(c)) break; b = q; }
  if (b == end) return fmn_sv_suffix(s, (int64_t)(a - d), FMN_STR(s)->units - cut);   /* nothing cut at the right: a suffix (STR-3) */
  return fmn_str_new((const char *)a, (int64_t)(b - a));
}
static fmn_ref fmn_us_trim(fmn_ref s) { return fmn_us_trim_gen(s, 1, 1); }
static fmn_ref fmn_us_trim_left(fmn_ref s) { return fmn_us_trim_gen(s, 1, 0); }
static fmn_ref fmn_us_trim_right(fmn_ref s) { return fmn_us_trim_gen(s, 0, 1); }

/* uncons: 0 for the empty string, else the first code point and the rest: a view when it is long enough, but a copy when the copy rule of
   fmn_strview.h says that it would keep a much larger text alive (then the cache lets go of that text too) */
static int fmn_us_uncons(fmn_ref s, uint32_t *c, fmn_ref *rest) {
  const unsigned char *d = (const unsigned char *)FMN_STR(s)->data, *p = d;
  if (FMN_STR(s)->len == 0) return 0;
  *c = fmn_us_get(&p);
  {
    int64_t units = FMN_STR(s)->units - (*c >= 0x10000u ? 2 : 1);      /* the count is known (STR-1) */
#ifdef FMN_RC
    int64_t n = FMN_STR(s)->len - (int64_t)(p - d);
    if (s->nptr != 0 && n >= FMN_SV_MIN) {
      int cached = FMN_STRVIEW(s)->parent == fmn_us_cs;
      if (fmn_sv_copies(s, n, cached)) {
        *rest = fmn_str_new_units((const char *)p, n, units);
        if (cached) fmn_us_release();
        return 1;
      }
    }
#endif
    *rest = fmn_sv_suffix(s, (int64_t)(p - d), units);
  }
  return 1;
}

/* filter, any, all: f is Char -> Bool */
static fmn_ref fmn_us_filter(fmn_ref f, fmn_ref s) {
  const unsigned char *p = (const unsigned char *)FMN_STR(s)->data, *end = p + FMN_STR(s)->len;
  char *buf = (char *)malloc((size_t)FMN_STR(s)->len + 1u), *o = buf;
  fmn_ref r;
  if (buf == NULL) fmn_oom();
  while (p < end) { uint32_t c = fmn_us_get(&p); if (fmn_ap1(f, 0u, fmn_w_c(c)).b) o += fmn_us_put(o, c); }
  r = fmn_str_new(buf, (int64_t)(o - buf));
  free(buf);
  return r;
}
static uint8_t fmn_us_any(fmn_ref f, fmn_ref s) {
  const unsigned char *p = (const unsigned char *)FMN_STR(s)->data, *end = p + FMN_STR(s)->len;
  while (p < end) { uint32_t c = fmn_us_get(&p); if (fmn_ap1(f, 0u, fmn_w_c(c)).b) return 1; }
  return 0;
}
static uint8_t fmn_us_all(fmn_ref f, fmn_ref s) {
  const unsigned char *p = (const unsigned char *)FMN_STR(s)->data, *end = p + FMN_STR(s)->len;
  while (p < end) { uint32_t c = fmn_us_get(&p); if (!fmn_ap1(f, 0u, fmn_w_c(c)).b) return 0; }
  return 1;
}

/* toInt: Elm's grammar (an optional + or -, then digits only; nothing else, no digits is Nothing) read in 64 bits:
   a value that does not fit gives Nothing (decision L14; Elm's JavaScript loses precision beyond 2^53) */
static int fmn_us_to_int(fmn_ref s, int64_t *out) {
  const char *d = FMN_STR(s)->data;
  int64_t n = FMN_STR(s)->len, i = 0;
  int neg = 0;
  uint64_t total = 0, limit;
  if (n > 0 && (d[0] == '+' || d[0] == '-')) { neg = d[0] == '-'; i = 1; }
  if (i == n) return 0;
  limit = neg ? (uint64_t)INT64_MAX + 1u : (uint64_t)INT64_MAX;
  for (; i < n; i++) {
    unsigned dig;
    if (d[i] < '0' || d[i] > '9') return 0;
    dig = (unsigned)(d[i] - '0');
    if (total > (limit - dig) / 10u) return 0;
    total = total * 10u + dig;
  }
  *out = neg ? (int64_t)(0u - total) : (int64_t)total;
  return 1;
}

/* toFloat: Elm accepts what JavaScript's +s reads as a decimal number, except the empty string and anything with white
   space or an x, b or o in it: [+-] (Infinity | digits [. [digits]] [e [+-] digits] | . digits [e [+-] digits]) */
static int fmn_us_to_float(fmn_ref s, double *out) {
  const char *d = FMN_STR(s)->data;
  int64_t n = FMN_STR(s)->len, i = 0, k;
  int digits = 0, neg = 0;
  char *tmp, *endp;
  for (k = 0; k < n; k++) { unsigned char c = (unsigned char)d[k]; if (c == 'x' || c == 'b' || c == 'o' || fmn_us_ws(c) || c >= 0x80u) return 0; }
  if (n == 0) return 0;
  if (d[i] == '+' || d[i] == '-') { neg = d[i] == '-'; i++; }
  if (n - i == 8 && memcmp(d + i, "Infinity", 8) == 0) { *out = neg ? -INFINITY : INFINITY; return 1; }
  while (i < n && d[i] >= '0' && d[i] <= '9') { i++; digits++; }
  if (i < n && d[i] == '.') { i++; while (i < n && d[i] >= '0' && d[i] <= '9') { i++; digits++; } }
  if (digits == 0) return 0;
  if (i < n && (d[i] == 'e' || d[i] == 'E')) {
    int64_t j = i + 1;
    int ed = 0;
    if (j < n && (d[j] == '+' || d[j] == '-')) j++;
    while (j < n && d[j] >= '0' && d[j] <= '9') { j++; ed++; }
    if (ed == 0) return 0;
    i = j;
  }
  if (i != n) return 0;
  tmp = (char *)malloc((size_t)n + 1u);
  if (tmp == NULL) fmn_oom();
  memcpy(tmp, d, (size_t)n); tmp[n] = 0;
  *out = strtod(tmp, &endp);
  free(tmp);
  return 1;
}

/* Char.fromCode: a surrogate, a negative number or a value above 0x10FFFF gives U+FFFD (decision L9) */
static uint32_t fmn_us_from_code(int64_t n) {
  if (n < 0 || n > 0x10FFFF || (n >= 0xD800 && n <= 0xDFFF)) return 0xFFFDu;
  return (uint32_t)n;
}
