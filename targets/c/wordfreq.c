/* wordfreq.c -- what the Ficcus compiler should emit for WordFreq.elm (C99).
 *
 *   gcc -std=c99 -pedantic -Wall -Wextra -O2 wordfreq.c -o wordfreq
 *
 * Tests Strings (UTF-8), a persistent red-black tree Dict (elm/core's insert and balance,
 * Dict.update = get then insert), lists and sorting.
 *   - String = RAW vector of bytes (len = bytes, no terminator); literals are static
 *     immortal objects; the empty string is a vector of length 0.
 *   - Characters are code points decoded on the fly (u8_decode); String.length is the
 *     number of code points (the Elm output counts UTF-16 units: equal for the BMP text
 *     used here). `compare` on Strings is bytewise, which is code point order.
 *   - toLower/toUpper/map are length preserving here (ASCII and Latin-1 letters), so a
 *     unique string is rewritten in place and a shared one is copied first (copy on
 *     write); a compiler emits the general two pass version (full Unicode case mapping is
 *     an open item, see the decisions file).
 *   - Dict = Rb { header, left, right, key, value, color } (nptr 3) or the scalar Empty.
 *     insert/balance take nodes apart with rb_open and rebuild with rb_make, reusing the
 *     memory of unique nodes, so a unique Dict is updated in place and a shared one is
 *     copied along the path (persistence).
 *   - Dict.update w bump d = get (borrowed lookup) then insert (consumes d, w): the Maybe is
 *     eliminated; a compiler could fuse the two traversals into one.
 *   - List String, List (String, Int): cons cells; the pair is flattened into the cell
 *     (records and tuples have value semantics: stored inline, only the key is a
 *     reference). reverse and the merge sort relink unique cells in place.
 */
#include <stdio.h>
#include <string.h>
#include <time.h>
#include "ficrt.h"

#define NUMLOOPS 5
#define Nil FIC_SCALAR(0)
#define Empty FIC_SCALAR(0)
typedef fic_ref Str;

static void tok_free(void *t) { if (t != NULL) fic_free_obj(t); }

/* ---- strings ------------------------------------------------------------------------- */
static const unsigned char *sd(Str s) { return FIC_VEC(s)->data; }
static int64_t sl(Str s) { return FIC_VEC(s)->len; }
static Str str_new(const void *p, int64_t n) {
  fic_ref v = fic_vec_new(n > 0 ? n : 1, 1, FIC_TAG_VEC_RAW);
  if (n > 0) memcpy(FIC_VEC(v)->data, p, (size_t)n);
  FIC_VEC(v)->len = n;
  return v;
}
static Str str_static(const char *z) {                    /* a literal: immortal, not counted */
  Str s = str_new(z, (int64_t)strlen(z));
  s->rc = FIC_IMMORTAL; fic_live_objects--;
  return s;
}
static Str str_unique(Str s) {                           /* copy on write */
  if (s->rc == 1) return s;
  { Str c = str_new(sd(s), sl(s)); s->rc--; return c; }
}
static Str str_concat2(Str a, Str b) {                    /* both borrowed */
  Str r = fic_vec_new(sl(a) + sl(b) > 0 ? sl(a) + sl(b) : 1, 1, FIC_TAG_VEC_RAW);
  memcpy(FIC_VEC(r)->data, sd(a), (size_t)sl(a));
  memcpy(FIC_VEC(r)->data + sl(a), sd(b), (size_t)sl(b));
  FIC_VEC(r)->len = sl(a) + sl(b);
  return r;
}
static int str_cmp(Str a, Str b) {                        /* both borrowed; code point order */
  int64_t n = sl(a) < sl(b) ? sl(a) : sl(b);
  int c = memcmp(sd(a), sd(b), (size_t)n);
  if (c != 0) return c < 0 ? -1 : 1;
  return sl(a) < sl(b) ? -1 : (sl(a) > sl(b) ? 1 : 0);
}

static uint32_t u8_decode(const unsigned char *p, int *n) {
  if (p[0] < 0x80) { *n = 1; return p[0]; }
  if (p[0] < 0xE0) { *n = 2; return ((uint32_t)(p[0] & 0x1F) << 6) | (p[1] & 0x3F); }
  if (p[0] < 0xF0) { *n = 3; return ((uint32_t)(p[0] & 0x0F) << 12) | ((uint32_t)(p[1] & 0x3F) << 6) | (p[2] & 0x3F); }
  *n = 4; return ((uint32_t)(p[0] & 0x07) << 18) | ((uint32_t)(p[1] & 0x3F) << 12) | ((uint32_t)(p[2] & 0x3F) << 6) | (p[3] & 0x3F);
}
static int u8_encode(uint32_t c, unsigned char *o) {
  if (c < 0x80) { o[0] = (unsigned char)c; return 1; }
  if (c < 0x800) { o[0] = (unsigned char)(0xC0 | (c >> 6)); o[1] = (unsigned char)(0x80 | (c & 0x3F)); return 2; }
  if (c < 0x10000) { o[0] = (unsigned char)(0xE0 | (c >> 12)); o[1] = (unsigned char)(0x80 | ((c >> 6) & 0x3F)); o[2] = (unsigned char)(0x80 | (c & 0x3F)); return 3; }
  o[0] = (unsigned char)(0xF0 | (c >> 18)); o[1] = (unsigned char)(0x80 | ((c >> 12) & 0x3F));
  o[2] = (unsigned char)(0x80 | ((c >> 6) & 0x3F)); o[3] = (unsigned char)(0x80 | (c & 0x3F));
  return 4;
}
static uint32_t to_lower(uint32_t c) {
  if (c >= 'A' && c <= 'Z') return c + 32;
  if (c >= 0xC0 && c <= 0xDE && c != 0xD7) return c + 32;
  return c;
}
static uint32_t to_upper(uint32_t c) {
  if (c >= 'a' && c <= 'z') return c - 32;
  if (c >= 0xE0 && c <= 0xFE && c != 0xF7) return c - 32;
  return c;
}
static uint32_t sep_to_space(uint32_t c) { return (c == ' ' || c == ',' || c == '.' || c == '\n') ? ' ' : c; }

/* String.map with a per character function that keeps each character's length: s consumed */
static Str str_map(uint32_t (*f)(uint32_t), Str s) {
  int64_t i = 0, n;
  s = str_unique(s);
  n = sl(s);
  while (i < n) {
    unsigned char *p = FIC_VEC(s)->data + i; int k, k2; unsigned char tmp[4];
    uint32_t c = u8_decode(p, &k);
    k2 = u8_encode(f(c), tmp);
    if (k2 != k) abort();                                 /* general case: two pass rebuild */
    memcpy(p, tmp, (size_t)k2);
    i += k;
  }
  return s;
}
static int64_t str_length_cp(Str s) {                     /* String.length: code points */
  int64_t i, n = 0;
  for (i = 0; i < sl(s); i++) if ((sd(s)[i] & 0xC0) != 0x80) n++;
  return n;
}

/* ---- List String ---------------------------------------------------------------------- */
typedef struct ConsS { fic_hdr h; fic_ref tl, hd; } ConsS;
#define TAG_CONSS 3
static fic_ref cons_s(fic_ref hd, fic_ref tl) {
  ConsS *c = (ConsS *)fic_alloc(sizeof(ConsS), TAG_CONSS, 2);
  c->tl = tl; c->hd = hd;
  return (fic_ref)c;
}
static fic_ref list_reverse(fic_ref l) {                  /* consumes l; unique cells relinked */
  fic_ref acc = Nil;
  while (!FIC_IS_SCALAR(l)) {
    ConsS *c = (ConsS *)l; fic_ref nx = c->tl;
    if (c->h.rc == 1) { c->tl = acc; acc = l; }
    else { fic_dup(c->hd); fic_dup(nx); c->h.rc--; acc = cons_s(c->hd, acc); }
    l = nx;
  }
  return acc;
}
static Str string_concat(fic_ref l) {                     /* consumes the list */
  int64_t total = 0, pos = 0; fic_ref p; Str r;
  for (p = l; !FIC_IS_SCALAR(p); p = ((ConsS *)p)->tl) total += sl(((ConsS *)p)->hd);
  r = fic_vec_new(total > 0 ? total : 1, 1, FIC_TAG_VEC_RAW);
  for (p = l; !FIC_IS_SCALAR(p); p = ((ConsS *)p)->tl) {
    Str h = ((ConsS *)p)->hd;
    memcpy(FIC_VEC(r)->data + pos, sd(h), (size_t)sl(h)); pos += sl(h);
  }
  FIC_VEC(r)->len = total;
  fic_drop(l);
  return r;
}
static int is_ws(unsigned char b) { return b == ' ' || b == '\t' || b == '\n' || b == '\r' || b == '\v' || b == '\f'; }
static fic_ref string_words(Str s) {                      /* s consumed; built from the end, so in order */
  fic_ref out = Nil; int64_t i = sl(s);
  while (i > 0) {
    int64_t end, start;
    while (i > 0 && is_ws(sd(s)[i - 1])) i--;
    end = i;
    while (i > 0 && !is_ws(sd(s)[i - 1])) i--;
    start = i;
    if (end > start) out = cons_s(str_new(sd(s) + start, end - start), out);
  }
  fic_drop(s);
  return out;
}

/* ---- Dict String Int: elm/core's red-black tree ---------------------------------------- */
typedef struct Rb { fic_hdr h; fic_ref l, r, key; int64_t val; int64_t color; } Rb;
#define TAG_RB 4
enum { BLACK = 0, RED = 1 };

static Rb *rb_open(fic_ref n, fic_ref *l, fic_ref *r, fic_ref *key, int64_t *val, int64_t *color) {
  Rb *b = (Rb *)n;
  *l = b->l; *r = b->r; *key = b->key; *val = b->val; *color = b->color;
  if (b->h.rc == 1) return b;
  fic_dup(*l); fic_dup(*r); fic_dup(*key); b->h.rc--;
  return NULL;
}
static fic_ref rb_make(Rb *tok, int64_t color, fic_ref key, int64_t val, fic_ref l, fic_ref r) {
  Rb *b = tok != NULL ? tok : (Rb *)fic_alloc(sizeof(Rb), TAG_RB, 3);
  b->l = l; b->r = r; b->key = key; b->val = val; b->color = color;
  return (fic_ref)b;
}
static int is_red(fic_ref n) { return !FIC_IS_SCALAR(n) && ((Rb *)n)->color == RED; }
static fic_ref recolor(fic_ref n, int64_t color) {        /* n a node, owned */
  if (((Rb *)n)->h.rc == 1) { ((Rb *)n)->color = color; return n; }
  { fic_ref l, r, k; int64_t v, c; Rb *t = rb_open(n, &l, &r, &k, &v, &c); return rb_make(t, color, k, v, l, r); }
}

static fic_ref balance(int64_t color, fic_ref key, int64_t val, fic_ref left, fic_ref right, Rb *tok) {
  if (is_red(right)) {
    if (is_red(left))                                      /* Red key value (Black l) (Black r) */
      return rb_make(tok, RED, key, val, recolor(left, BLACK), recolor(right, BLACK));
    {                                                      /* color rK rV (Red key value left rLeft) rRight */
      fic_ref rl, rr, rk; int64_t rv, rc; Rb *tr = rb_open(right, &rl, &rr, &rk, &rv, &rc);
      fic_ref nl = rb_make(tr, RED, key, val, left, rl);
      return rb_make(tok, color, rk, rv, nl, rr);
    }
  }
  if (is_red(left) && is_red(((Rb *)left)->l)) {           /* Red lK lV (Black llK ..) (Black key value lRight right) */
    fic_ref ll, lr, lk, lll, llr, llk; int64_t lv, lc, llv, llc;
    Rb *tl = rb_open(left, &ll, &lr, &lk, &lv, &lc);
    Rb *tll = rb_open(ll, &lll, &llr, &llk, &llv, &llc);
    fic_ref nl = rb_make(tll, BLACK, llk, llv, lll, llr);
    fic_ref nr = rb_make(tok, BLACK, key, val, lr, right);
    return rb_make(tl, RED, lk, lv, nl, nr);
  }
  return rb_make(tok, color, key, val, left, right);
}

static fic_ref insert_help(fic_ref key, int64_t val, fic_ref d) {       /* key, d owned */
  fic_ref l, r, k; int64_t v, c; Rb *t; int cmp;
  if (FIC_IS_SCALAR(d)) return rb_make(NULL, RED, key, val, Empty, Empty);
  cmp = str_cmp(key, ((Rb *)d)->key);
  t = rb_open(d, &l, &r, &k, &v, &c);
  if (cmp < 0) return balance(c, k, v, insert_help(key, val, l), r, t);
  if (cmp > 0) return balance(c, k, v, l, insert_help(key, val, r), t);
  fic_drop(key);                                           /* EQ: keep the old key, new value */
  return rb_make(t, c, k, val, l, r);
}
static fic_ref dict_insert(fic_ref key, int64_t val, fic_ref d) {
  fic_ref root = insert_help(key, val, d);
  if (is_red(root)) root = recolor(root, BLACK);
  return root;
}
static const Rb *dict_get(fic_ref d, Str key) {                           /* borrowed; NULL = Nothing */
  while (!FIC_IS_SCALAR(d)) {
    const Rb *n = (const Rb *)d; int c = str_cmp(key, n->key);
    if (c == 0) return n;
    d = c < 0 ? n->l : n->r;
  }
  return NULL;
}
static fic_ref dict_update_bump(Str w, fic_ref d) {                       /* Dict.update w bump d */
  const Rb *n = dict_get(d, w);
  return dict_insert(w, n != NULL ? n->val + 1 : 1, d);
}
static int64_t dict_size(fic_ref d) {
  const Rb *n;
  if (FIC_IS_SCALAR(d)) return 0;
  n = (const Rb *)d;
  return dict_size(n->l) + 1 + dict_size(n->r);
}

/* ---- List (String, Int) and its merge sort ---------------------------------------------- */
typedef struct ConsKV { fic_hdr h; fic_ref tl, key; int64_t n; } ConsKV;
#define TAG_CONSKV 5
static ConsKV *kv_open(fic_ref c, fic_ref *tl, fic_ref *key, int64_t *n) {
  ConsKV *b = (ConsKV *)c;
  *tl = b->tl; *key = b->key; *n = b->n;
  if (b->h.rc == 1) return b;
  fic_dup(*tl); fic_dup(*key); b->h.rc--;
  return NULL;
}
static fic_ref kv_make(ConsKV *tok, fic_ref key, int64_t n, fic_ref tl) {
  ConsKV *b = tok != NULL ? tok : (ConsKV *)fic_alloc(sizeof(ConsKV), TAG_CONSKV, 2);
  b->tl = tl; b->key = key; b->n = n;
  return (fic_ref)b;
}
static fic_ref dict_to_list(fic_ref d, fic_ref acc) {                       /* Dict.toList: foldr, d borrowed */
  const Rb *n;
  if (FIC_IS_SCALAR(d)) return acc;
  n = (const Rb *)d;
  return dict_to_list(n->l, kv_make(NULL, fic_dup(n->key), n->val, dict_to_list(n->r, acc)));
}
static int64_t kv_length(fic_ref l) { int64_t n = 0; for (; !FIC_IS_SCALAR(l); l = ((ConsKV *)l)->tl) n++; return n; }

static int kv_before(const ConsKV *a, const ConsKV *b) {  /* byCountThenWord a b == LT */
  if (a->n != b->n) return a->n > b->n;
  return str_cmp(a->key, b->key) < 0;
}
static fic_ref kv_merge(fic_ref a, fic_ref b) {
  fic_ref tl, key; int64_t n; ConsKV *t;
  if (FIC_IS_SCALAR(a)) return b;
  if (FIC_IS_SCALAR(b)) return a;
  if (kv_before((ConsKV *)b, (ConsKV *)a)) {
    t = kv_open(b, &tl, &key, &n);
    return kv_make(t, key, n, kv_merge(a, tl));
  }
  t = kv_open(a, &tl, &key, &n);
  return kv_make(t, key, n, kv_merge(tl, b));
}
static fic_ref kv_split(fic_ref l, int64_t k, fic_ref *rest) {              /* first k elements; *rest the others */
  fic_ref tl, key, first; int64_t n; ConsKV *t;
  if (k == 0 || FIC_IS_SCALAR(l)) { *rest = l; return Nil; }
  t = kv_open(l, &tl, &key, &n);
  first = kv_split(tl, k - 1, rest);
  return kv_make(t, key, n, first);
}
static fic_ref kv_sort(fic_ref l, int64_t len) {
  fic_ref rest, a;
  if (len <= 1) return l;
  a = kv_split(l, len / 2, &rest);
  return kv_merge(kv_sort(a, len / 2), kv_sort(rest, len - len / 2));
}
static fic_ref kv_reverse(fic_ref l) {
  fic_ref acc = Nil;
  while (!FIC_IS_SCALAR(l)) {
    fic_ref tl, key; int64_t n; ConsKV *t = kv_open(l, &tl, &key, &n);
    acc = kv_make(t, key, n, acc); l = tl;
  }
  return acc;
}
static int64_t word_hash(Str w) {
  int64_t i = 0, h = 7;
  while (i < sl(w)) { int k; uint32_t c = u8_decode(sd(w) + i, &k); h = (h * 31 + c) % 1000003; i += k; }
  return h;
}

/* ---- the program --------------------------------------------------------------------------- */
static const int64_t vocabSize = 5000, tokenCount = 200000;
static Str syllables_arr, vocab_arr, empty_str, sep_comma, sep_stop, sep_nl, sep_sp;

static Str syllable(int64_t i) {                           /* borrowed result */
  fic_ref *p = (fic_ref *)fic_vec_get(syllables_arr, i);
  return p != NULL ? *p : empty_str;
}
static Str wordOf(int64_t k) {
  int64_t n = k + 256; Str acc = empty_str;
  fic_dup(acc);
  while (n != 0) {
    Str nw = str_concat2(syllable(n % 16), acc);
    fic_drop(acc); acc = nw; n /= 16;
  }
  return acc;
}
static void init_globals(void) {
  static const char *syl[16] = { "ka", "k\xC3\xA9", "k\xC3\xBC", "k\xC3\xB6", "sa", "s\xC3\xA9", "s\xC3\xBC", "s\xC3\xB6",
                                 "ma", "m\xC3\xA9", "m\xC3\xBC", "m\xC3\xB6", "ta", "t\xC3\xA9", "t\xC3\xBC", "t\xC3\xB6" };
  int i;
  empty_str = str_static(""); sep_comma = str_static(", "); sep_stop = str_static(". ");
  sep_nl = str_static("\n"); sep_sp = str_static(" ");
  syllables_arr = fic_vec_new(16, sizeof(fic_ref), FIC_TAG_VEC_REF);
  for (i = 0; i < 16; i++) { Str s = str_new(syl[i], (int64_t)strlen(syl[i])); syllables_arr = fic_vec_push(syllables_arr, &s); }
  vocab_arr = fic_vec_new(vocabSize, sizeof(fic_ref), FIC_TAG_VEC_REF);
  for (i = 0; i < vocabSize; i++) { Str w = wordOf(i); vocab_arr = fic_vec_push(vocab_arr, &w); }
}

static Str capitalize(Str w) {                              /* String.toUpper (String.left 1 w) ++ String.dropLeft 1 w */
  int k; Str first, rest, up, r;
  (void)u8_decode(sd(w), &k);
  first = str_new(sd(w), k);
  rest = str_new(sd(w) + k, sl(w) - k);
  up = str_map(to_upper, first);
  r = str_concat2(up, rest);
  fic_drop(up); fic_drop(rest);
  return r;
}

static fic_ref generate(int64_t count, int64_t seed) {
  fic_ref acc = Nil;
  for (; count != 0; count--) {
    int64_t s1 = (seed * 48271) % 2147483647, s2 = (s1 * 48271) % 2147483647, s3 = (s2 * 48271) % 2147483647;
    int64_t x = s1 % vocabSize;
    Str w = *(Str *)fic_vec_get(vocab_arr, x * x / vocabSize), cased, sep;
    switch (s2 % 8) {
      case 0: cased = capitalize(w); break;
      case 1: cased = str_map(to_upper, str_new(sd(w), sl(w))); break;
      default: cased = fic_dup(w); break;
    }
    switch (s3 % 16) {
      case 0: sep = sep_comma; break;
      case 1: sep = sep_stop; break;
      case 2: sep = sep_nl; break;
      default: sep = sep_sp; break;
    }
    acc = cons_s(fic_dup(sep), cons_s(cased, acc));
    seed = s3;
  }
  return list_reverse(acc);
}

static int64_t run(int verbose) {
  Str text, lowered; fic_ref ws, dict = Empty, sorted, p; int64_t nwords = 0, distinct, i, sum = 0, len;
  text = string_concat(generate(tokenCount, 20251105));
  lowered = str_map(sep_to_space, str_map(to_lower, fic_dup(text)));   /* text is used again below: shared, so copied */
  ws = string_words(lowered);
  for (p = ws; !FIC_IS_SCALAR(p); p = ((ConsS *)p)->tl) nwords++;      /* List.length ws (borrowed) */
  while (!FIC_IS_SCALAR(ws)) {                                         /* List.foldl (Dict.update w bump) Dict.empty ws */
    ConsS *c = (ConsS *)ws; fic_ref tl = c->tl, hd = c->hd;
    if (c->h.rc == 1) tok_free(c); else { fic_dup(tl); fic_dup(hd); c->h.rc--; }
    dict = dict_update_bump(hd, dict);
    ws = tl;
  }
  len = 0;
  sorted = dict_to_list(dict, Nil);
  len = kv_length(sorted);
  sorted = kv_sort(sorted, len);
  distinct = dict_size(dict);
  for (p = sorted, i = 0; !FIC_IS_SCALAR(p); p = ((ConsKV *)p)->tl, i++)
    sum = (sum + (i + 1) * ((ConsKV *)p)->n + word_hash(((ConsKV *)p)->key)) % 1000000007;
  if (verbose) {
    printf("text length: %lld\r\n", (long long)str_length_cp(text));
    printf("words: %lld\r\n", (long long)nwords);
    printf("distinct: %lld\r\n", (long long)distinct);
    for (p = sorted, i = 0; i < 10 && !FIC_IS_SCALAR(p); p = ((ConsKV *)p)->tl, i++) {
      const ConsKV *e = (const ConsKV *)p;
      printf("  %lld. %.*s %lld\r\n", (long long)(i + 1), (int)sl(e->key), (const char *)sd(e->key), (long long)e->n);
    }
    printf("checksum: %lld\r\n", (long long)sum);
    {
      fic_ref rv = kv_reverse(sorted);                                 /* last use of sorted: relinked in place */
      printf("least frequent: ");
      for (p = rv, i = 0; i < 3 && !FIC_IS_SCALAR(p); p = ((ConsKV *)p)->tl, i++) {
        const ConsKV *e = (const ConsKV *)p;
        printf("%s%.*s %lld", i ? ", " : "", (int)sl(e->key), (const char *)sd(e->key), (long long)e->n);
      }
      printf("\r\n");
      fic_drop(rv);
    }
    printf("(text is %lld bytes)\r\n", (long long)sl(text));
  } else fic_drop(sorted);
  fic_drop(dict); fic_drop(text);
  return sum;
}

/* Persistence: a Dict that is still referenced elsewhere must be copied along the path, not changed. */
static int persistence_check(void) {
  fic_ref d1 = Empty, d2; int i, ok = 1; char buf[16];
  for (i = 0; i < 1000; i++) { sprintf(buf, "w%04d", i); d1 = dict_update_bump(str_new(buf, (int64_t)strlen(buf)), d1); }
  d2 = fic_dup(d1);                                        /* d1 is used again below: shared */
  for (i = 500; i < 1500; i++) { sprintf(buf, "w%04d", i); d2 = dict_update_bump(str_new(buf, (int64_t)strlen(buf)), d2); }
  { Str k = str_new("w0700", 5); const Rb *a = dict_get(d1, k), *b = dict_get(d2, k);
    ok = ok && a != NULL && b != NULL && a->val == 1 && b->val == 2;
    fic_drop(k); }
  { Str k = str_new("w1200", 5); ok = ok && dict_get(d1, k) == NULL && dict_get(d2, k) != NULL; fic_drop(k); }
  ok = ok && dict_size(d1) == 1000 && dict_size(d2) == 1500;
  fic_drop(d1); fic_drop(d2);
  return ok;
}

int main(void) {
  int i; int64_t sink = 0; size_t allocs; clock_t strt, stop;
  init_globals();
  printf("(persistence check %s)\r\n", persistence_check() ? "ok" : "FAILED");
  fic_total_allocs = 0;
  run(1);
  allocs = fic_total_allocs;
  strt = clock();
  for (i = 0; i < NUMLOOPS; i++) sink += run(0);
  stop = clock();
  fic_drop(syllables_arr); fic_drop(vocab_arr);
  printf("(%d runs in %ld milliseconds, check %lld; %zu allocations per run, %zu objects still live)\r\n", NUMLOOPS,
         (long)((stop - strt) * 1000L / CLOCKS_PER_SEC), (long long)sink, allocs, fic_live_objects);
  return fic_live_objects == 0 ? 0 : 1;
}
