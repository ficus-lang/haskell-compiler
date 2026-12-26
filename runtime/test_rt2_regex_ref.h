/* RT-PERF2 5: the regex engine as it was before (runtime/fmn_regex.h of c7768bc0), the reference of test_rt2_regex.c. Not a copy to edit: the only
   change is the names (fmn_re_ -> fmn_ro_, FMN_RE_ -> FMN_RO_, N_xxx -> NO_xxx, FN -> FNO), so that it can be in one program with the new engine. */
/* The kernel of elm/regex (decision L24; STAGE4-PLAN section 8; detail in docs/REGEX-KERNEL.md). Emitted only into programs that use a
   fmn_ro_ function (after fmn_ustring.h, which gives the UTF-8 readers and the case tables).

   An ECMAScript 262 subset (the dialect of Elm's `RegExp` without flags `u` `s` `y` `d`): classes, `.`, anchors, `\b \B`, groups,
   non capturing groups, backreferences, lookahead and lookbehind, greedy and lazy quantifiers, `\d \w \s` with the JavaScript
   meanings, the flags `i` and `m`. Not supported (the pattern is invalid, `fromString` gives Nothing): named groups, `\k`, `\p`, `\P`,
   inline flags `(?i)`. The subject is valid UTF-8 and the engine works on code points: `.` and a class match one code point (L24);
   the index of a match counts UTF-16 units (STR-2).

   A pattern is compiled to a program of int32 words (the Regex value is a raw vector holding it). The matcher is a backtracking
   machine with an EXPLICIT stack (no C recursion on the subject): the stack holds choice points and undo records of captures and loop
   registers, so a failure restores the state exactly. The number of steps of one search is limited (FMN_RO_BUDGET), as is the stack
   (FMN_RO_MAX_STACK): exceeding either is resource exhaustion, which ends the program like a stack overflow does (message and abort;
   `fmn_ro_exhausted_hook` is for the tests). Scratch memory (parser tables, matcher stack) is plain malloc, released before a
   function returns; counted objects are the Regex (vector), the capture vector and the strings, all results are owned.

   Ownership: every argument is BORROWED (STAGE4-PLAN section 8.1 letters `b`; the Int arguments are scalars). */

#ifndef FMN_RO_BUDGET
#define FMN_RO_BUDGET 400000000ull       /* steps of one search (one call of fmn_ro_exec) */
#endif
#ifndef FMN_RO_MAX_STACK
#define FMN_RO_MAX_STACK ((size_t)1 << 25)   /* entries of the backtracking stack (24 bytes each) */
#endif
#define FMN_RO_MAX_DEPTH 200             /* nesting of groups, lookarounds and quantified groups in a pattern */
#define FMN_RO_MAGIC 0x46524531          /* a valid program; 0 in the first word: the pattern was invalid */

static void (*fmn_ro_exhausted_hook)(const char *) = NULL;
static void fmn_ro_exhausted(const char *what) {
  if (fmn_ro_exhausted_hook != NULL) { fmn_ro_exhausted_hook(what); return; }
  fprintf(stderr, "Firmiana: a regular expression exceeded its %s\n", what);
  abort();
}

/* ---------------------------------------------------------------- program layout ----
   word 0 magic, 1 groups (without group 0), 2 registers, 3 flags (1 i, 2 m), 4 number of code words,
   5 first byte of a match that must start with a fixed literal (-1: none), 6 1 if the match must start at 0 (^ without m) */
#define FMN_RO_HDR 7
enum {
  FMN_RO_MATCH = 1, FMN_RO_CHAR, FMN_RO_ANY, FMN_RO_CLASS,           /* | 0x100: backward (lookbehind) */
  FMN_RO_JMP, FMN_RO_SPLIT, FMN_RO_SAVE, FMN_RO_BOL, FMN_RO_EOL, FMN_RO_WORDB, FMN_RO_NWORDB,
  FMN_RO_BACKREF, FMN_RO_RESETCAPS, FMN_RO_SETREG, FMN_RO_MARK, FMN_RO_LOOP, FMN_RO_ENDITER,
  FMN_RO_LOOKSTART, FMN_RO_LOOKEND, FMN_RO_REPEAT1
};
#define FMN_RO_BACK 0x100

/* ---------------------------------------------------------------- case folding ----
   ES Canonicalize without the u flag: the full upper case of the code point if it is one code point, and an ASCII result only from
   an ASCII code point. */
static uint32_t fmn_ro_canon(uint32_t c) {
  const fmn_case_map *m;
  if (c < 0x80u) return (c >= 'a' && c <= 'z') ? c - 32u : c;
  m = fmn_us_find(fmn_upper_tab, FMN_UPPER_TAB_N, c);
  if (m == NULL || m->n != 1 || m->to[0] < 0x80u) return c;
  return m->to[0];
}

/* ---------------------------------------------------------------- the compiler ---- */
typedef struct fmn_ro_node {
  int32_t type, a, b, c, glo, ghi, child, next, last;
} fmn_ro_node;
enum { NO_EMPTY, NO_CHAR, NO_ANY, NO_CLASS, NO_SEQ, NO_ALT, NO_GROUP, NO_REP, NO_BOL, NO_EOL, NO_WORDB, NO_NWORDB, NO_LOOK, NO_BACKREF };

typedef struct fmn_ro_cc {
  const unsigned char *p, *end;
  int ci, ml, err, depth;
  int total_groups, groups;                       /* in the whole pattern (prescan), allocated so far */
  const unsigned char **nmp; int *nml, *nmi; int nnamed, ncapn; /* the named groups (prescan): name, length, group number */
  fmn_ro_node *nodes; size_t nn, ncap;
  uint32_t *pool; size_t np, pcap;                /* ranges of the classes: pairs lo, hi */
  uint32_t *tmp; size_t nt, tcap;                 /* the class being built */
  int32_t *code; size_t nc, ccap;
  int nregs;
} fmn_ro_cc;

static void *fmn_ro_grow(void *p, size_t *cap, size_t need, size_t esz) {
  if (need > *cap) {
    size_t nc = *cap ? *cap * 2 : 64;
    void *q;
    while (nc < need) nc *= 2;
    q = realloc(p, nc * esz);
    if (q == NULL) abort();
    *cap = nc; return q;
  }
  return p;
}

static int fmn_ro_new(fmn_ro_cc *cc, int type) {
  fmn_ro_node *n;
  cc->nodes = (fmn_ro_node *)fmn_ro_grow(cc->nodes, &cc->ncap, cc->nn + 1, sizeof(fmn_ro_node));
  n = &cc->nodes[cc->nn];
  memset(n, 0, sizeof *n);
  n->type = type; n->child = n->next = n->last = -1;
  return (int)cc->nn++;
}
#define FNO(i) (cc->nodes[i])

static void fmn_ro_append(fmn_ro_cc *cc, int list, int node) {
  if (FNO(list).child < 0) FNO(list).child = node; else FNO(FNO(list).last).next = node;
  FNO(list).last = node;
}

static void fmn_ro_tadd(fmn_ro_cc *cc, uint32_t lo, uint32_t hi) {
  cc->tmp = (uint32_t *)fmn_ro_grow(cc->tmp, &cc->tcap, cc->nt + 2, sizeof(uint32_t));
  cc->tmp[cc->nt++] = lo; cc->tmp[cc->nt++] = hi;
}

static int fmn_ro_cmp_range(const void *a, const void *b) {
  const uint32_t *x = (const uint32_t *)a, *y = (const uint32_t *)b;
  return x[0] < y[0] ? -1 : x[0] > y[0] ? 1 : x[1] < y[1] ? -1 : x[1] > y[1] ? 1 : 0;
}

/* sort and merge the ranges of tmp from index `from` */
static void fmn_ro_tnorm(fmn_ro_cc *cc, size_t from) {
  size_t i, o = from, n = (cc->nt - from) / 2;
  if (n < 2) return;
  qsort(cc->tmp + from, n, 2 * sizeof(uint32_t), fmn_ro_cmp_range);
  for (i = from + 2; i < cc->nt; i += 2) {
    if ((uint64_t)cc->tmp[i] <= (uint64_t)cc->tmp[o + 1] + 1u) { if (cc->tmp[i + 1] > cc->tmp[o + 1]) cc->tmp[o + 1] = cc->tmp[i + 1]; }
    else { o += 2; cc->tmp[o] = cc->tmp[i]; cc->tmp[o + 1] = cc->tmp[i + 1]; }
  }
  cc->nt = o + 2;
}

/* the ranges of \d \w \s (positive) appended to tmp */
static void fmn_ro_tescape(fmn_ro_cc *cc, int e) {
  size_t from = cc->nt;
  int neg = (e == 'D' || e == 'W' || e == 'S');
  switch (e) {
  case 'd': case 'D': fmn_ro_tadd(cc, '0', '9'); break;
  case 'w': case 'W': fmn_ro_tadd(cc, '0', '9'); fmn_ro_tadd(cc, 'A', 'Z'); fmn_ro_tadd(cc, '_', '_'); fmn_ro_tadd(cc, 'a', 'z'); break;
  default:
    fmn_ro_tadd(cc, 9, 13); fmn_ro_tadd(cc, 32, 32); fmn_ro_tadd(cc, 0xA0, 0xA0); fmn_ro_tadd(cc, 0x1680, 0x1680);
    fmn_ro_tadd(cc, 0x2000, 0x200A); fmn_ro_tadd(cc, 0x2028, 0x2029); fmn_ro_tadd(cc, 0x202F, 0x202F); fmn_ro_tadd(cc, 0x205F, 0x205F);
    fmn_ro_tadd(cc, 0x3000, 0x3000); fmn_ro_tadd(cc, 0xFEFF, 0xFEFF); break;
  }
  fmn_ro_tnorm(cc, from);
  if (neg) {                                       /* complement within 0..10FFFF */
    size_t i, n = cc->nt - from;
    uint32_t *old = (uint32_t *)malloc(n * sizeof(uint32_t)), next = 0;
    if (old == NULL) abort();
    memcpy(old, cc->tmp + from, n * sizeof(uint32_t));
    cc->nt = from;
    for (i = 0; i < n; i += 2) { if (old[i] > next) fmn_ro_tadd(cc, next, old[i] - 1u); next = old[i + 1] + 1u; }
    if (next <= 0x10FFFFu) fmn_ro_tadd(cc, next, 0x10FFFFu);
    free(old);
  }
}

static int fmn_ro_is_escape_class(int e) { return e == 'd' || e == 'D' || e == 'w' || e == 'W' || e == 's' || e == 'S'; }
static int fmn_ro_hexv(int c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; }
static int fmn_ro_isdigit(int c) { return c >= '0' && c <= '9'; }

static uint32_t fmn_ro_getcp(fmn_ro_cc *cc) { const unsigned char *q = cc->p; uint32_t c = fmn_us_get(&q); cc->p = q; return c; }

/* the hex digits at p: n of them, or -1 */
static int64_t fmn_ro_hex(const unsigned char *p, const unsigned char *end, int n) {
  int64_t v = 0; int i;
  if (end - p < n) return -1;
  for (i = 0; i < n; i++) { int h = fmn_ro_hexv(p[i]); if (h < 0) return -1; v = v * 16 + h; }
  return v;
}

/* A character escape after the backslash (cc->p is at the character after it): the code point, or -1 for an error. in_class: inside [...]. */
static int64_t fmn_ro_char_escape(fmn_ro_cc *cc, int in_class) {
  uint32_t e;
  int64_t v;
  if (cc->p >= cc->end) return -1;
  e = fmn_ro_getcp(cc);
  switch (e) {
  case 'f': return 12; case 'n': return 10; case 'r': return 13; case 't': return 9; case 'v': return 11;
  case 'c':
    if (cc->p < cc->end) {
      int l = *cc->p;
      if ((l >= 'a' && l <= 'z') || (l >= 'A' && l <= 'Z') || (in_class && (fmn_ro_isdigit(l) || l == '_'))) { cc->p++; return l % 32; }
    }
    cc->p--;                                       /* Annex B: the backslash is a literal and the c follows */
    return '\\';
  case '0': case '1': case '2': case '3': case '4': case '5': case '6': case '7': {
    /* legacy octal escape: up to three digits, value at most 0377 */
    int64_t o = (int64_t)(e - '0');
    int n = 1;
    while (cc->p < cc->end && *cc->p >= '0' && *cc->p <= '7' && n < 3 && o * 8 + (*cc->p - '0') <= 0377) { o = o * 8 + (*cc->p - '0'); cc->p++; n++; }
    return o; }
  case 'x': v = fmn_ro_hex(cc->p, cc->end, 2); if (v < 0) return 'x'; cc->p += 2; return v;
  case 'u':
    v = fmn_ro_hex(cc->p, cc->end, 4);
    if (v < 0) return 'u';
    cc->p += 4;
    if (v >= 0xD800 && v <= 0xDBFF && cc->end - cc->p >= 6 && cc->p[0] == '\\' && cc->p[1] == 'u') {
      int64_t lo = fmn_ro_hex(cc->p + 2, cc->end, 4);
      if (lo >= 0xDC00 && lo <= 0xDFFF) { cc->p += 6; return 0x10000 + ((v - 0xD800) << 10) + (lo - 0xDC00); }
    }
    return v;
  case 'k': return cc->nnamed ? -1 : 'k';          /* with named groups only \k<name> (an atom) is valid; without, an identity escape */
  /* \p and \P: identity escapes (the letters p, P), exactly as Elm under node, whose RegExp has no u flag: `\p{Letter}` is the
     text "p{Letter}" (default below) */
  case 'b': if (in_class) return 8; return -1;
  case '8': case '9': return e;
  default: return e;                               /* identity escape */
  }
}

/* one class atom: a code point (*cp >= 0) or an escape class appended to tmp (returns 2); 0 on error */
static int fmn_ro_class_atom(fmn_ro_cc *cc, int64_t *cp) {
  uint32_t c = fmn_ro_getcp(cc);
  if (c != '\\') { *cp = c; return 1; }
  if (cc->p >= cc->end) return 0;
  if (fmn_ro_is_escape_class(*cc->p)) { fmn_ro_tescape(cc, *cc->p); cc->p++; return 2; }
  *cp = fmn_ro_char_escape(cc, 1);
  return *cp < 0 ? 0 : 1;
}

static int fmn_ro_class_node(fmn_ro_cc *cc, size_t from, int neg) {
  int n = fmn_ro_new(cc, NO_CLASS);
  size_t k = cc->nt - from;
  fmn_ro_tnorm(cc, from);
  k = cc->nt - from;
  cc->pool = (uint32_t *)fmn_ro_grow(cc->pool, &cc->pcap, cc->np + k, sizeof(uint32_t));
  if (k > 0) memcpy(cc->pool + cc->np, cc->tmp + from, k * sizeof(uint32_t));
  FNO(n).a = (int32_t)cc->np; FNO(n).b = (int32_t)(k / 2); FNO(n).c = neg;
  cc->np += k; cc->nt = from;
  return n;
}

static int fmn_ro_parse_class(fmn_ro_cc *cc) {            /* after '[' */
  size_t from = cc->nt;
  int neg = 0;
  if (cc->p < cc->end && *cc->p == '^') { neg = 1; cc->p++; }
  for (;;) {
    int64_t lo, hi; int ka, kb;
    if (cc->p >= cc->end) { cc->err = 1; return -1; }
    if (*cc->p == ']') { cc->p++; break; }
    ka = fmn_ro_class_atom(cc, &lo);
    if (ka == 0) { cc->err = 1; return -1; }
    if (ka == 1 && cc->p + 1 < cc->end && *cc->p == '-' && cc->p[1] != ']') {
      const unsigned char *save = cc->p;
      cc->p++;
      kb = fmn_ro_class_atom(cc, &hi);
      if (kb == 0) { cc->err = 1; return -1; }
      if (kb == 1) {
        if (lo > hi) { cc->err = 1; return -1; }
        fmn_ro_tadd(cc, (uint32_t)lo, (uint32_t)hi);
        continue;
      }
      /* Annex B: a class escape as the end of a range makes the `-` a literal */
      fmn_ro_tadd(cc, (uint32_t)lo, (uint32_t)lo); fmn_ro_tadd(cc, '-', '-');
      (void)save;
      continue;
    }
    if (ka == 1) fmn_ro_tadd(cc, (uint32_t)lo, (uint32_t)lo);
  }
  return fmn_ro_class_node(cc, from, neg);
}

/* a quantifier at p: 1 and the bounds (max -1: unbounded) if there is one (consumed), else 0 */
static int fmn_ro_quant(fmn_ro_cc *cc, int64_t *mn, int64_t *mx) {
  const unsigned char *p = cc->p;
  if (p >= cc->end) return 0;
  if (*p == '*') { *mn = 0; *mx = -1; cc->p++; return 1; }
  if (*p == '+') { *mn = 1; *mx = -1; cc->p++; return 1; }
  if (*p == '?') { *mn = 0; *mx = 1; cc->p++; return 1; }
  if (*p == '{') {
    int64_t a = 0, b;
    int digits = 0;
    p++;
    while (p < cc->end && fmn_ro_isdigit(*p)) { a = a * 10 + (*p - '0'); if (a > 2147483647) a = 2147483647; p++; digits++; }
    if (digits == 0) return 0;
    if (p < cc->end && *p == '}') { *mn = *mx = a; cc->p = p + 1; return 1; }
    if (p < cc->end && *p == ',') {
      p++;
      if (p < cc->end && *p == '}') { *mn = a; *mx = -1; cc->p = p + 1; return 1; }
      b = 0; digits = 0;
      while (p < cc->end && fmn_ro_isdigit(*p)) { b = b * 10 + (*p - '0'); if (b > 2147483647) b = 2147483647; p++; digits++; }
      if (digits == 0 || p >= cc->end || *p != '}') return 0;
      *mn = a; *mx = b; cc->p = p + 1;
      if (a > b) cc->err = 1;
      return 1;
    }
  }
  return 0;
}

static int fmn_ro_parse_disj(fmn_ro_cc *cc);

static int fmn_ro_parse_term(fmn_ro_cc *cc) {
  uint32_t c;
  int atom = -1, quantifiable = 1, g0 = cc->groups;
  int64_t mn, mx;
  c = fmn_ro_getcp(cc);
  switch (c) {
  case '^': return fmn_ro_new(cc, NO_BOL);
  case '$': return fmn_ro_new(cc, NO_EOL);
  case '.': atom = fmn_ro_new(cc, NO_ANY); break;
  case '*': case '+': case '?': cc->err = 1; return -1;
  case '{': cc->p--; if (fmn_ro_quant(cc, &mn, &mx)) { cc->err = 1; return -1; } cc->p++; atom = fmn_ro_new(cc, NO_CHAR); FNO(atom).a = '{'; break;
  case '[': atom = fmn_ro_parse_class(cc); break;
  case '(': {
    int kind = 0, behind = 0, neg = 0, idx = 0, body;
    if (cc->p < cc->end && *cc->p == '?') {
      cc->p++;
      if (cc->p >= cc->end) { cc->err = 1; return -1; }
      if (*cc->p == ':') { cc->p++; kind = 1; }
      else if (*cc->p == '=' || *cc->p == '!') { neg = *cc->p == '!'; cc->p++; kind = 2; }
      else if (*cc->p == '<' && cc->p + 1 < cc->end && (cc->p[1] == '=' || cc->p[1] == '!')) { neg = cc->p[1] == '!'; behind = 1; cc->p += 2; kind = 2; }
      else if (*cc->p == '<') {                     /* (?<name>...): an ordinary capturing group (the name was read by the prescan) */
        while (cc->p < cc->end && *cc->p != '>') cc->p++;
        if (cc->p >= cc->end) { cc->err = 1; return -1; }
        cc->p++; idx = ++cc->groups;
      }
      else { cc->err = 1; return -1; }              /* (?i) and the like: not supported */
    } else idx = ++cc->groups;
    body = fmn_ro_parse_disj(cc);
    if (cc->err) return -1;
    if (cc->p >= cc->end || *cc->p != ')') { cc->err = 1; return -1; }
    cc->p++;
    if (kind == 2) { atom = fmn_ro_new(cc, NO_LOOK); FNO(atom).a = behind; FNO(atom).b = neg; FNO(atom).child = body; quantifiable = !behind; }
    else if (kind == 1) atom = body;
    else { atom = fmn_ro_new(cc, NO_GROUP); FNO(atom).a = idx; FNO(atom).child = body; }
    break; }
  case '\\': {
    uint32_t e;
    if (cc->p >= cc->end) { cc->err = 1; return -1; }
    e = *cc->p;
    if (e == 'b') { cc->p++; return fmn_ro_new(cc, NO_WORDB); }
    if (e == 'B') { cc->p++; return fmn_ro_new(cc, NO_NWORDB); }
    if (fmn_ro_is_escape_class((int)e)) { size_t from = cc->nt; cc->p++; fmn_ro_tescape(cc, (int)e); atom = fmn_ro_class_node(cc, from, 0); break; }
    if (e == 'k' && cc->nnamed) {                    /* \k<name> */
      const unsigned char *q = cc->p + 1, *st;
      int k, found = -1;
      if (q >= cc->end || *q != '<') { cc->err = 1; return -1; }
      st = ++q;
      while (q < cc->end && *q != '>') q++;
      if (q >= cc->end) { cc->err = 1; return -1; }
      for (k = 0; k < cc->nnamed; k++) if (cc->nml[k] == (int)(q - st) && memcmp(cc->nmp[k], st, (size_t)(q - st)) == 0) found = cc->nmi[k];
      if (found < 0) { cc->err = 1; return -1; }
      cc->p = q + 1; atom = fmn_ro_new(cc, NO_BACKREF); FNO(atom).a = found; break;
    }
    if (e >= '1' && e <= '9') {                      /* backreference, or a legacy escape when the number is too large */
      const unsigned char *q = cc->p;
      int64_t v = 0;
      while (q < cc->end && fmn_ro_isdigit(*q) && v < 100000) { v = v * 10 + (*q - '0'); q++; }
      if (v <= cc->total_groups) { cc->p = q; atom = fmn_ro_new(cc, NO_BACKREF); FNO(atom).a = (int32_t)v; break; }
    }
    {
      int64_t v = fmn_ro_char_escape(cc, 0);
      if (v < 0) { cc->err = 1; return -1; }
      atom = fmn_ro_new(cc, NO_CHAR); FNO(atom).a = (int32_t)v;
    }
    break; }
  default: atom = fmn_ro_new(cc, NO_CHAR); FNO(atom).a = (int32_t)c; break;
  }
  if (cc->err || atom < 0) { cc->err = 1; return -1; }
  if (!quantifiable) return atom;
  if (fmn_ro_quant(cc, &mn, &mx)) {
    int rep;
    if (cc->err) return -1;
    rep = fmn_ro_new(cc, NO_REP);
    FNO(rep).a = (int32_t)mn; FNO(rep).b = (int32_t)mx; FNO(rep).child = atom; FNO(rep).glo = g0 + 1; FNO(rep).ghi = cc->groups; FNO(rep).c = 1;
    if (cc->p < cc->end && *cc->p == '?') { cc->p++; FNO(rep).c = 0; }
    return rep;
  }
  return atom;
}

static int fmn_ro_parse_alt(fmn_ro_cc *cc) {
  int seq = fmn_ro_new(cc, NO_SEQ);
  while (cc->p < cc->end && *cc->p != '|' && *cc->p != ')') {
    int t = fmn_ro_parse_term(cc);
    if (cc->err) return -1;
    fmn_ro_append(cc, seq, t);
  }
  return seq;
}

static int fmn_ro_parse_disj(fmn_ro_cc *cc) {
  int alt, first;
  if (++cc->depth > FMN_RO_MAX_DEPTH) { cc->err = 1; return -1; }
  alt = fmn_ro_new(cc, NO_ALT);
  for (;;) {
    int s = fmn_ro_parse_alt(cc);
    if (cc->err) return -1;
    fmn_ro_append(cc, alt, s);
    if (cc->p < cc->end && *cc->p == '|') { cc->p++; continue; }
    break;
  }
  cc->depth--;
  first = FNO(alt).child;
  return FNO(first).next < 0 ? first : alt;
}

/* the number of capture groups of the pattern: a `(` that is not escaped, not in a class and not followed by `?`, or followed by `?<` and a
   name (the name is checked and recorded in cc; an invalid or repeated name is an error) */
static int fmn_ro_count_groups(fmn_ro_cc *cc, const unsigned char *p, const unsigned char *end) {
  int n = 0, in_class = 0;
  while (p < end) {
    unsigned char c = *p++;
    if (c == '\\') { if (p < end) p++; }
    else if (in_class) { if (c == ']') in_class = 0; }
    else if (c == '[') in_class = 1;
    else if (c == '(') {
      if (!(p < end && *p == '?')) n++;
      else if (p + 1 < end && p[1] == '<' && !(p + 2 < end && (p[2] == '=' || p[2] == '!'))) {
        const unsigned char *st = p + 2, *q = st;
        int k;
        n++;
        while (q < end && *q != '>') {
          unsigned char d = *q;
          if (!((d >= 'a' && d <= 'z') || (d >= 'A' && d <= 'Z') || d == '_' || d == '$' || d >= 0x80 || (q > st && d >= '0' && d <= '9'))) { cc->err = 1; return n; }
          q++;
        }
        if (q >= end || q == st) { cc->err = 1; return n; }
        for (k = 0; k < cc->nnamed; k++) if (cc->nml[k] == (int)(q - st) && memcmp(cc->nmp[k], st, (size_t)(q - st)) == 0) { cc->err = 1; return n; }
        if (cc->nnamed == cc->ncapn) {
          size_t cap = (size_t)cc->ncapn;
          cc->nmp = (const unsigned char **)fmn_ro_grow((void *)cc->nmp, &cap, (size_t)cc->nnamed + 1, sizeof *cc->nmp);
          cc->ncapn = (int)cap;
          cc->nml = (int *)realloc(cc->nml, cap * sizeof(int)); cc->nmi = (int *)realloc(cc->nmi, cap * sizeof(int));
          if (cc->nml == NULL || cc->nmi == NULL) abort();
        }
        cc->nmp[cc->nnamed] = st; cc->nml[cc->nnamed] = (int)(q - st); cc->nmi[cc->nnamed] = n; cc->nnamed++;
      }
    }
  }
  return n;
}

/* can the node match the empty string (so that an iteration of a loop can make no progress) */
static int fmn_ro_can_empty(fmn_ro_cc *cc, int n) {
  int k;
  switch (FNO(n).type) {
  case NO_CHAR: case NO_ANY: case NO_CLASS: return 0;
  case NO_SEQ: for (k = FNO(n).child; k >= 0; k = FNO(k).next) if (!fmn_ro_can_empty(cc, k)) return 0; return 1;
  case NO_ALT: for (k = FNO(n).child; k >= 0; k = FNO(k).next) if (fmn_ro_can_empty(cc, k)) return 1; return 0;
  case NO_GROUP: return fmn_ro_can_empty(cc, FNO(n).child);
  case NO_REP: return FNO(n).a == 0 || fmn_ro_can_empty(cc, FNO(n).child);
  default: return 1;
  }
}

static void fmn_ro_emit(fmn_ro_cc *cc, int32_t w) {
  cc->code = (int32_t *)fmn_ro_grow(cc->code, &cc->ccap, cc->nc + 1, sizeof(int32_t));
  cc->code[cc->nc++] = w;
}

static int fmn_ro_is_atom(fmn_ro_cc *cc, int n) {
  if (FNO(n).type == NO_SEQ && FNO(n).child >= 0 && FNO(FNO(n).child).next < 0) return fmn_ro_is_atom(cc, FNO(n).child);
  return FNO(n).type == NO_CHAR || FNO(n).type == NO_ANY || FNO(n).type == NO_CLASS;
}

static void fmn_ro_gen(fmn_ro_cc *cc, int n, int back);

static void fmn_ro_gen_atom(fmn_ro_cc *cc, int n, int back) {
  int32_t bk = back ? FMN_RO_BACK : 0;
  while (FNO(n).type == NO_SEQ) n = FNO(n).child;
  switch (FNO(n).type) {
  case NO_CHAR: fmn_ro_emit(cc, FMN_RO_CHAR | bk); fmn_ro_emit(cc, (int32_t)(cc->ci ? fmn_ro_canon((uint32_t)FNO(n).a) : (uint32_t)FNO(n).a)); break;
  case NO_ANY: fmn_ro_emit(cc, FMN_RO_ANY | bk); break;
  default: {
    int32_t k;
    fmn_ro_emit(cc, FMN_RO_CLASS | bk); fmn_ro_emit(cc, FNO(n).c); fmn_ro_emit(cc, FNO(n).b);
    for (k = 0; k < FNO(n).b * 2; k++) fmn_ro_emit(cc, (int32_t)cc->pool[FNO(n).a + k]);
    break; }
  }
}

static void fmn_ro_gen_rep(fmn_ro_cc *cc, int n, int back) {
  int child = FNO(n).child, greedy = FNO(n).c, glo = FNO(n).glo, ghi = FNO(n).ghi;
  int64_t mn = FNO(n).a, mx = FNO(n).b;
  int empty, resets = ghi >= glo;
  size_t head, body, patch, patch2;
  if (mx == 0) return;
  if (!back && fmn_ro_is_atom(cc, child)) {          /* one character per iteration: no counters, one backtrack record */
    fmn_ro_emit(cc, FMN_RO_REPEAT1); fmn_ro_emit(cc, (int32_t)mn); fmn_ro_emit(cc, (int32_t)mx); fmn_ro_emit(cc, greedy);
    fmn_ro_gen_atom(cc, child, 0);
    return;
  }
  empty = fmn_ro_can_empty(cc, child);
  if (!empty && mx < 0 && mn <= 1) {                 /* x* and x+ without counters */
    head = cc->nc;
    if (mn == 0) {
      fmn_ro_emit(cc, FMN_RO_SPLIT); fmn_ro_emit(cc, 0); fmn_ro_emit(cc, 0); patch = head + 1;     /* first, second */
      body = cc->nc;
      if (resets) { fmn_ro_emit(cc, FMN_RO_RESETCAPS); fmn_ro_emit(cc, glo); fmn_ro_emit(cc, ghi); }
      fmn_ro_gen(cc, child, back);
      fmn_ro_emit(cc, FMN_RO_JMP); fmn_ro_emit(cc, (int32_t)head);
      if (greedy) { cc->code[patch] = (int32_t)body; cc->code[patch + 1] = (int32_t)cc->nc; }
      else { cc->code[patch] = (int32_t)cc->nc; cc->code[patch + 1] = (int32_t)body; }
    } else {
      body = cc->nc;
      if (resets) { fmn_ro_emit(cc, FMN_RO_RESETCAPS); fmn_ro_emit(cc, glo); fmn_ro_emit(cc, ghi); }
      fmn_ro_gen(cc, child, back);
      fmn_ro_emit(cc, FMN_RO_SPLIT); patch = cc->nc; fmn_ro_emit(cc, 0); fmn_ro_emit(cc, 0);
      if (greedy) { cc->code[patch] = (int32_t)body; cc->code[patch + 1] = (int32_t)cc->nc; }
      else { cc->code[patch] = (int32_t)cc->nc; cc->code[patch + 1] = (int32_t)body; }
    }
    return;
  }
  if (!empty && mn == 0 && mx == 1) {                /* x? */
    fmn_ro_emit(cc, FMN_RO_SPLIT); patch = cc->nc; fmn_ro_emit(cc, 0); fmn_ro_emit(cc, 0);
    body = cc->nc;
    fmn_ro_gen(cc, child, back);
    if (greedy) { cc->code[patch] = (int32_t)body; cc->code[patch + 1] = (int32_t)cc->nc; }
    else { cc->code[patch] = (int32_t)cc->nc; cc->code[patch + 1] = (int32_t)body; }
    return;
  }
  {                                                  /* the general loop with a counter (and a mark when an iteration can be empty) */
    int32_t creg = cc->nregs++, mreg = empty ? cc->nregs++ : -1;
    fmn_ro_emit(cc, FMN_RO_SETREG); fmn_ro_emit(cc, creg); fmn_ro_emit(cc, 0);
    head = cc->nc;
    fmn_ro_emit(cc, FMN_RO_LOOP); fmn_ro_emit(cc, creg); fmn_ro_emit(cc, (int32_t)mn); fmn_ro_emit(cc, (int32_t)mx); fmn_ro_emit(cc, greedy);
    patch2 = cc->nc; fmn_ro_emit(cc, 0);
    if (empty) { fmn_ro_emit(cc, FMN_RO_MARK); fmn_ro_emit(cc, mreg); }
    if (resets) { fmn_ro_emit(cc, FMN_RO_RESETCAPS); fmn_ro_emit(cc, glo); fmn_ro_emit(cc, ghi); }
    fmn_ro_gen(cc, child, back);
    fmn_ro_emit(cc, FMN_RO_ENDITER); fmn_ro_emit(cc, creg); fmn_ro_emit(cc, mreg); fmn_ro_emit(cc, (int32_t)mn); fmn_ro_emit(cc, (int32_t)head);
    cc->code[patch2] = (int32_t)cc->nc;
  }
}

static void fmn_ro_gen(fmn_ro_cc *cc, int n, int back) {
  int k;
  switch (FNO(n).type) {
  case NO_EMPTY: break;
  case NO_CHAR: case NO_ANY: case NO_CLASS: fmn_ro_gen_atom(cc, n, back); break;
  case NO_SEQ:
    if (!back) { for (k = FNO(n).child; k >= 0; k = FNO(k).next) fmn_ro_gen(cc, k, back); }
    else {
      int cnt = 0, i;
      int *kids;
      for (k = FNO(n).child; k >= 0; k = FNO(k).next) cnt++;
      kids = (int *)malloc((size_t)(cnt + 1) * sizeof(int));
      if (kids == NULL) abort();
      i = 0;
      for (k = FNO(n).child; k >= 0; k = FNO(k).next) kids[i++] = k;
      while (i > 0) fmn_ro_gen(cc, kids[--i], back);
      free(kids);
    }
    break;
  case NO_ALT: {
    size_t *js, njs = 0, i, nalt = 0;
    for (k = FNO(n).child; k >= 0; k = FNO(k).next) nalt++;
    js = (size_t *)malloc(nalt * sizeof(size_t));
    if (js == NULL) abort();
    for (k = FNO(n).child; k >= 0; k = FNO(k).next) {
      if (FNO(k).next >= 0) {
        size_t sp;
        fmn_ro_emit(cc, FMN_RO_SPLIT); sp = cc->nc; fmn_ro_emit(cc, (int32_t)(cc->nc + 2)); fmn_ro_emit(cc, 0);
        fmn_ro_gen(cc, k, back);
        fmn_ro_emit(cc, FMN_RO_JMP);
        js[njs++] = cc->nc; fmn_ro_emit(cc, 0);
        cc->code[sp + 1] = (int32_t)cc->nc;
      } else fmn_ro_gen(cc, k, back);
    }
    for (i = 0; i < njs; i++) cc->code[js[i]] = (int32_t)cc->nc;
    free(js);
    break; }
  case NO_GROUP:
    fmn_ro_emit(cc, FMN_RO_SAVE); fmn_ro_emit(cc, back ? 2 * FNO(n).a + 1 : 2 * FNO(n).a);
    fmn_ro_gen(cc, FNO(n).child, back);
    fmn_ro_emit(cc, FMN_RO_SAVE); fmn_ro_emit(cc, back ? 2 * FNO(n).a : 2 * FNO(n).a + 1);
    break;
  case NO_REP: fmn_ro_gen_rep(cc, n, back); break;
  case NO_BOL: fmn_ro_emit(cc, FMN_RO_BOL); break;
  case NO_EOL: fmn_ro_emit(cc, FMN_RO_EOL); break;
  case NO_WORDB: fmn_ro_emit(cc, FMN_RO_WORDB); break;
  case NO_NWORDB: fmn_ro_emit(cc, FMN_RO_NWORDB); break;
  case NO_BACKREF: fmn_ro_emit(cc, FMN_RO_BACKREF | (back ? FMN_RO_BACK : 0)); fmn_ro_emit(cc, FNO(n).a); break;
  case NO_LOOK: {
    size_t patch;
    fmn_ro_emit(cc, FMN_RO_LOOKSTART); fmn_ro_emit(cc, FNO(n).b); patch = cc->nc; fmn_ro_emit(cc, 0);
    fmn_ro_gen(cc, FNO(n).child, FNO(n).a);
    fmn_ro_emit(cc, FMN_RO_LOOKEND); fmn_ro_emit(cc, FNO(n).b);
    cc->code[patch] = (int32_t)cc->nc;
    break; }
  default: break;
  }
}

/* Compile: flags 1 = case insensitive, 2 = multiline. The result is a raw vector of the program; an invalid pattern gives a vector
   whose magic word is 0. */
static fmn_ref fmn_ro_compile(int64_t flags, fmn_ref pat) {
  fmn_ro_cc cc;
  fmn_ref r;
  int root = -1;
  int32_t hdr[FMN_RO_HDR];
  size_t bytes;
  memset(&cc, 0, sizeof cc);
  cc.p = (const unsigned char *)FMN_STR(pat)->data; cc.end = cc.p + FMN_STR(pat)->len;
  cc.ci = (flags & 1) != 0; cc.ml = (flags & 2) != 0;
  cc.total_groups = fmn_ro_count_groups(&cc, cc.p, cc.end);
  root = fmn_ro_parse_disj(&cc);
  if (!cc.err && cc.p != cc.end) cc.err = 1;                       /* a `)` without its `(` */
  memset(hdr, 0, sizeof hdr);
  if (!cc.err) {
    int32_t i = 0;
    fmn_ro_gen(&cc, root, 0);
    fmn_ro_emit(&cc, FMN_RO_MATCH);
    hdr[0] = FMN_RO_MAGIC; hdr[1] = cc.groups; hdr[2] = cc.nregs; hdr[3] = (int32_t)flags; hdr[4] = (int32_t)cc.nc; hdr[5] = -1; hdr[6] = 0;
    while (cc.code[i] == FMN_RO_SAVE) i += 2;                      /* a literal first character, or a ^ at the start */
    if (cc.code[i] == FMN_RO_CHAR && !cc.ci) {
      char b[4]; fmn_us_put(b, (uint32_t)cc.code[i + 1]); hdr[5] = (unsigned char)b[0];
    } else if (cc.code[i] == FMN_RO_BOL && !cc.ml) hdr[6] = 1;
  }
  bytes = sizeof hdr + (cc.err ? 0 : cc.nc * sizeof(int32_t));
  r = fmn_vec_new((int64_t)bytes, 1, FMN_TAG_VEC_RAW);
  FMN_VEC(r)->len = (int64_t)bytes;
  memcpy(FMN_VEC(r)->data, hdr, sizeof hdr);
  if (!cc.err) memcpy(FMN_VEC(r)->data + sizeof hdr, cc.code, cc.nc * sizeof(int32_t));
  free(cc.nodes); free(cc.pool); free(cc.tmp); free(cc.code); free((void *)cc.nmp); free(cc.nml); free(cc.nmi);
  return r;
}

static uint8_t fmn_ro_valid(fmn_ref re) { return ((const int32_t *)FMN_VEC(re)->data)[0] == FMN_RO_MAGIC; }
static int64_t fmn_ro_groups(fmn_ref re) { return ((const int32_t *)FMN_VEC(re)->data)[1]; }
static uint8_t fmn_ro_eq(fmn_ref a, fmn_ref b) {
  return FMN_VEC(a)->len == FMN_VEC(b)->len && memcmp(FMN_VEC(a)->data, FMN_VEC(b)->data, (size_t)FMN_VEC(a)->len) == 0;
}

/* ---------------------------------------------------------------- the matcher ---- */
enum { FMN_RO_E_CHOICE, FMN_RO_E_CAP, FMN_RO_E_REG, FMN_RO_E_RANGEG, FMN_RO_E_RANGEL, FMN_RO_E_LOOKP, FMN_RO_E_LOOKN };
typedef struct fmn_ro_ent { int64_t pos, aux; int32_t pc, kind; } fmn_ro_ent;
typedef struct fmn_ro_vm {
  const int32_t *code; int ci, ml;
  const unsigned char *s; int64_t len;
  fmn_ro_ent *st; size_t sp, cap;
  int64_t *regs, *caps;
  int ncaps, nregs;
  uint64_t steps;
  int status;                                      /* 0 ok, 1 budget exhausted, 2 stack exhausted */
} fmn_ro_vm;

static int fmn_ro_push(fmn_ro_vm *vm, int kind, int32_t pc, int64_t pos, int64_t aux) {
  fmn_ro_ent *e;
  if (vm->sp == vm->cap) {
    size_t nc = vm->cap ? vm->cap * 2 : 1024;
    fmn_ro_ent *q;
    if (nc > FMN_RO_MAX_STACK) nc = FMN_RO_MAX_STACK;
    if (nc == vm->cap) { vm->status = 2; return 0; }
    q = (fmn_ro_ent *)realloc(vm->st, nc * sizeof(fmn_ro_ent));
    if (q == NULL) { vm->status = 2; return 0; }
    vm->st = q; vm->cap = nc;
  }
  e = &vm->st[vm->sp++];
  e->kind = kind; e->pc = pc; e->pos = pos; e->aux = aux;
  return 1;
}

static int fmn_ro_is_lt(uint32_t c) { return c == 10 || c == 13 || c == 0x2028u || c == 0x2029u; }

static int fmn_ro_in_ranges(const int32_t *r, int32_t n, uint32_t c) {
  int32_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int32_t mid = (lo + hi) / 2;
    if (c < (uint32_t)r[2 * mid]) hi = mid - 1; else if (c > (uint32_t)r[2 * mid + 1]) lo = mid + 1; else return 1;
  }
  return 0;
}

/* a code point against a class: with the i flag any code point of the same canonical form counts */
static int fmn_ro_class_test(const fmn_ro_vm *vm, const int32_t *a, uint32_t ch) {
  int r = fmn_ro_in_ranges(a + 3, a[2], ch);
  if (!r && vm->ci) {
    uint32_t cn = fmn_ro_canon(ch), l;
    if (cn != ch) r = fmn_ro_in_ranges(a + 3, a[2], cn);
    if (!r) { l = fmn_us_clower(cn); if (l != cn && l != ch && fmn_ro_canon(l) == cn) r = fmn_ro_in_ranges(a + 3, a[2], l); }
    if (!r) { l = fmn_us_clower(ch); if (l != ch && l != cn && fmn_ro_canon(l) == cn) r = fmn_ro_in_ranges(a + 3, a[2], l); }
  }
  return r != a[1];
}

/* the length in words of a character instruction */
static int fmn_ro_atom_len(const int32_t *a) {
  switch (a[0] & 0xFF) { case FMN_RO_CHAR: return 2; case FMN_RO_ANY: return 1; default: return 3 + 2 * a[2]; }
}

/* one character: forward reads the code point at *pos, backward the one before it */
static int fmn_ro_step(const fmn_ro_vm *vm, const int32_t *a, int64_t *pos) {
  uint32_t ch;
  const unsigned char *q;
  if (a[0] & FMN_RO_BACK) {
    if (*pos <= 0) return 0;
    q = vm->s + *pos; ch = fmn_us_prev(vm->s, &q); *pos = q - vm->s;
  } else {
    if (*pos >= vm->len) return 0;
    q = vm->s + *pos; ch = fmn_us_get(&q); *pos = q - vm->s;
  }
  switch (a[0] & 0xFF) {
  case FMN_RO_CHAR: return vm->ci ? fmn_ro_canon(ch) == (uint32_t)a[1] : ch == (uint32_t)a[1];
  case FMN_RO_ANY: return !fmn_ro_is_lt(ch);
  default: return fmn_ro_class_test(vm, a, ch);
  }
}

static int fmn_ro_wordch(const fmn_ro_vm *vm, int64_t at) {      /* ASCII word character at byte at (outside: no) */
  unsigned char c;
  if (at < 0 || at >= vm->len) return 0;
  c = vm->s[at];
  return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}
static int fmn_ro_lt_before(const fmn_ro_vm *vm, int64_t pos) {
  const unsigned char *q;
  if (pos <= 0) return 0;
  q = vm->s + pos;
  return fmn_ro_is_lt(fmn_us_prev(vm->s, &q));
}
static int fmn_ro_lt_after(const fmn_ro_vm *vm, int64_t pos) {
  const unsigned char *q;
  if (pos >= vm->len) return 0;
  q = vm->s + pos;
  return fmn_ro_is_lt(fmn_us_get(&q));
}

static int fmn_ro_undo(fmn_ro_vm *vm, const fmn_ro_ent *e) {
  if (e->kind == FMN_RO_E_CAP) { vm->caps[e->pc] = e->pos; return 1; }
  if (e->kind == FMN_RO_E_REG) { vm->regs[e->pc] = e->pos; return 1; }
  return 0;
}

/* The search at one start position. Returns 1 (match; vm->caps filled), 0, or -1 (resource exhaustion; vm->status says which). */
static int fmn_ro_run(fmn_ro_vm *vm, int64_t start) {
  const int32_t *code = vm->code;
  int64_t pos = start;
  int32_t pc = 0;
  int i;
  vm->sp = 0;
  for (i = 0; i < vm->ncaps; i++) vm->caps[i] = -1;
  for (i = 0; i < vm->nregs; i++) vm->regs[i] = 0;
  vm->caps[0] = start;
#define FMN_RO_PUSH(kind, pc_, pos_, aux_) do { if (!fmn_ro_push(vm, (kind), (pc_), (pos_), (aux_))) return -1; } while (0)
  for (;;) {
    if (++vm->steps > FMN_RO_BUDGET) { vm->status = 1; return -1; }
    switch (code[pc] & 0xFF) {
    case FMN_RO_MATCH: vm->caps[1] = pos; return 1;
    case FMN_RO_CHAR: case FMN_RO_ANY: case FMN_RO_CLASS:
      if (!fmn_ro_step(vm, code + pc, &pos)) goto fail;
      pc += fmn_ro_atom_len(code + pc);
      continue;
    case FMN_RO_JMP: pc = code[pc + 1]; continue;
    case FMN_RO_SPLIT: FMN_RO_PUSH(FMN_RO_E_CHOICE, code[pc + 2], pos, 0); pc = code[pc + 1]; continue;
    case FMN_RO_SAVE:
      FMN_RO_PUSH(FMN_RO_E_CAP, code[pc + 1], vm->caps[code[pc + 1]], 0);
      vm->caps[code[pc + 1]] = pos; pc += 2; continue;
    case FMN_RO_BOL: if (pos == 0 || (vm->ml && fmn_ro_lt_before(vm, pos))) { pc++; continue; } goto fail;
    case FMN_RO_EOL: if (pos == vm->len || (vm->ml && fmn_ro_lt_after(vm, pos))) { pc++; continue; } goto fail;
    case FMN_RO_WORDB: if (fmn_ro_wordch(vm, pos - 1) != fmn_ro_wordch(vm, pos)) { pc++; continue; } goto fail;
    case FMN_RO_NWORDB: if (fmn_ro_wordch(vm, pos - 1) == fmn_ro_wordch(vm, pos)) { pc++; continue; } goto fail;
    case FMN_RO_BACKREF: {
      int64_t a = vm->caps[2 * code[pc + 1]], b = vm->caps[2 * code[pc + 1] + 1];
      if (a < 0 || b < 0) { pc += 2; continue; }       /* a group that has not taken part matches the empty string */
      if (!vm->ci) {
        int64_t n = b - a;
        if (code[pc] & FMN_RO_BACK) { if (pos < n || memcmp(vm->s + pos - n, vm->s + a, (size_t)n) != 0) goto fail; pos -= n; }
        else { if (vm->len - pos < n || memcmp(vm->s + pos, vm->s + a, (size_t)n) != 0) goto fail; pos += n; }
      } else if (code[pc] & FMN_RO_BACK) {
        const unsigned char *p1 = vm->s + b, *p2 = vm->s + pos;
        while (p1 > vm->s + a) {
          uint32_t c1, c2;
          if (p2 <= vm->s) goto fail;
          c1 = fmn_us_prev(vm->s, &p1); c2 = fmn_us_prev(vm->s, &p2);
          if (c1 != c2 && fmn_ro_canon(c1) != fmn_ro_canon(c2)) goto fail;
        }
        pos = p2 - vm->s;
      } else {
        const unsigned char *p1 = vm->s + a, *p2 = vm->s + pos, *e1 = vm->s + b;
        while (p1 < e1) {
          uint32_t c1, c2;
          if (p2 >= vm->s + vm->len) goto fail;
          c1 = fmn_us_get(&p1); c2 = fmn_us_get(&p2);
          if (c1 != c2 && fmn_ro_canon(c1) != fmn_ro_canon(c2)) goto fail;
        }
        pos = p2 - vm->s;
      }
      pc += 2; continue; }
    case FMN_RO_RESETCAPS: {
      int32_t g;
      for (g = code[pc + 1]; g <= code[pc + 2]; g++) {
        if (vm->caps[2 * g] != -1) { FMN_RO_PUSH(FMN_RO_E_CAP, 2 * g, vm->caps[2 * g], 0); vm->caps[2 * g] = -1; }
        if (vm->caps[2 * g + 1] != -1) { FMN_RO_PUSH(FMN_RO_E_CAP, 2 * g + 1, vm->caps[2 * g + 1], 0); vm->caps[2 * g + 1] = -1; }
      }
      pc += 3; continue; }
    case FMN_RO_SETREG: FMN_RO_PUSH(FMN_RO_E_REG, code[pc + 1], vm->regs[code[pc + 1]], 0); vm->regs[code[pc + 1]] = code[pc + 2]; pc += 3; continue;
    case FMN_RO_MARK: FMN_RO_PUSH(FMN_RO_E_REG, code[pc + 1], vm->regs[code[pc + 1]], 0); vm->regs[code[pc + 1]] = pos; pc += 2; continue;
    case FMN_RO_LOOP: {                                /* c min max greedy exit */
      int64_t n = vm->regs[code[pc + 1]], mn = code[pc + 2], mx = code[pc + 3];
      if (n < mn) { pc += 6; continue; }
      if (mx >= 0 && n >= mx) { pc = code[pc + 5]; continue; }
      if (code[pc + 4]) { FMN_RO_PUSH(FMN_RO_E_CHOICE, code[pc + 5], pos, 0); pc += 6; }
      else { FMN_RO_PUSH(FMN_RO_E_CHOICE, pc + 6, pos, 0); pc = code[pc + 5]; }
      continue; }
    case FMN_RO_ENDITER: {                             /* c mark min head */
      int64_t n = vm->regs[code[pc + 1]];
      if (code[pc + 2] >= 0 && n >= code[pc + 3] && vm->regs[code[pc + 2]] == pos) goto fail;   /* an empty iteration beyond the minimum */
      FMN_RO_PUSH(FMN_RO_E_REG, code[pc + 1], n, 0);
      vm->regs[code[pc + 1]] = n + 1;
      pc = code[pc + 4]; continue; }
    case FMN_RO_LOOKSTART: FMN_RO_PUSH(code[pc + 1] ? FMN_RO_E_LOOKN : FMN_RO_E_LOOKP, code[pc + 2], pos, 0); pc += 3; continue;
    case FMN_RO_LOOKEND: {
      size_t k = vm->sp, j;
      while (k > 0 && vm->st[k - 1].kind != FMN_RO_E_LOOKP && vm->st[k - 1].kind != FMN_RO_E_LOOKN) k--;
      k--;                                             /* the marker */
      if (code[pc + 1] == 0) {                         /* positive: keep the undo records, drop the choices, go back to the start */
        pos = vm->st[k].pos;
        for (j = k + 1; j < vm->sp; j++) if (vm->st[j].kind == FMN_RO_E_CAP || vm->st[j].kind == FMN_RO_E_REG) vm->st[k++] = vm->st[j];
        vm->sp = k; pc += 2; continue;
      }
      while (vm->sp > k + 1) { vm->sp--; fmn_ro_undo(vm, &vm->st[vm->sp]); }   /* negative: the lookahead matched, so this fails */
      vm->sp = k;
      goto fail; }
    case FMN_RO_REPEAT1: {                             /* min max greedy atom */
      int64_t mn = code[pc + 1], mx = code[pc + 2], p = pos, cnt = 0, plo = pos;
      const int32_t *atom = code + pc + 4;
      int32_t next = pc + 4 + fmn_ro_atom_len(atom);
      if (code[pc + 3]) {
        while (mx < 0 || cnt < mx) {
          int64_t q = p;
          if (++vm->steps > FMN_RO_BUDGET) { vm->status = 1; return -1; }
          if (!fmn_ro_step(vm, atom, &q)) break;
          p = q; cnt++;
          if (cnt == mn) plo = p;
        }
        if (cnt < mn) goto fail;
        if (p > plo) FMN_RO_PUSH(FMN_RO_E_RANGEG, pc, plo, p);
      } else {
        while (cnt < mn) {
          if (++vm->steps > FMN_RO_BUDGET) { vm->status = 1; return -1; }
          if (!fmn_ro_step(vm, atom, &p)) goto fail;
          cnt++;
        }
        if (mx < 0 || cnt < mx) FMN_RO_PUSH(FMN_RO_E_RANGEL, pc, p, cnt);
      }
      pos = p; pc = next; continue; }
    default: return 0;
    }
  fail:
    for (;;) {
      fmn_ro_ent *e;
      if (vm->sp == 0) return 0;
      if (++vm->steps > FMN_RO_BUDGET) { vm->status = 1; return -1; }
      e = &vm->st[vm->sp - 1];
      switch (e->kind) {
      case FMN_RO_E_CHOICE: pc = e->pc; pos = e->pos; vm->sp--; goto resume;
      case FMN_RO_E_CAP: case FMN_RO_E_REG: fmn_ro_undo(vm, e); vm->sp--; continue;
      case FMN_RO_E_LOOKP: vm->sp--; continue;
      case FMN_RO_E_LOOKN: pc = e->pc; pos = e->pos; vm->sp--; goto resume;
      case FMN_RO_E_RANGEG: {                          /* a shorter run of the same atom: one code point less */
        int64_t cur = e->aux;
        const unsigned char *q = vm->s + cur;
        const int32_t *atom = code + e->pc + 4;
        fmn_us_prev(vm->s, &q);
        cur = q - vm->s;
        pc = e->pc + 4 + fmn_ro_atom_len(atom); pos = cur;
        if (cur > e->pos) e->aux = cur; else vm->sp--;
        goto resume; }
      case FMN_RO_E_RANGEL: {                          /* one more iteration */
        int64_t cur = e->pos, cnt = e->aux + 1, mx = code[e->pc + 2];
        const int32_t *atom = code + e->pc + 4;
        int32_t save_pc = e->pc;
        vm->sp--;
        if (!fmn_ro_step(vm, atom, &cur)) continue;
        if (mx < 0 || cnt < mx) { if (!fmn_ro_push(vm, FMN_RO_E_RANGEL, save_pc, cur, cnt)) return -1; }
        pc = save_pc + 4 + fmn_ro_atom_len(atom); pos = cur;
        goto resume; }
      default: vm->sp--; continue;
      }
    }
  resume: ;
  }
#undef FMN_RO_PUSH
}

/* Regex.find and friends: the match with the leftmost start at or after the byte offset `from` (a character boundary; `fromindex` is the
   index of `from` in UTF-16 units). The result is a raw vector of int64: 0 entries for no match, else
   [start byte, end byte, start index, end index, then start and end byte of each group (-1: did not take part)]. */
static fmn_ref fmn_ro_exec(fmn_ref re, fmn_ref str, int64_t from, int64_t fromindex) {
  const int32_t *prog = (const int32_t *)FMN_VEC(re)->data;
  int64_t len = FMN_STR(str)->len, s, groups = prog[1], n = 4 + 2 * groups, i;
  fmn_ro_vm vm;
  fmn_ref out;
  int found = 0, r = 0;
  if (prog[0] != FMN_RO_MAGIC || from < 0 || from > len) { out = fmn_vec_new(1, 8, FMN_TAG_VEC_RAW); FMN_VEC(out)->len = 0; return out; }
  memset(&vm, 0, sizeof vm);
  vm.code = prog + FMN_RO_HDR; vm.ci = prog[3] & 1; vm.ml = (prog[3] & 2) != 0;
  vm.s = (const unsigned char *)FMN_STR(str)->data; vm.len = len;
  vm.ncaps = (int)(2 * (groups + 1)); vm.nregs = prog[2];
  vm.caps = (int64_t *)malloc((size_t)vm.ncaps * sizeof(int64_t));
  vm.regs = (int64_t *)malloc((size_t)(vm.nregs > 0 ? vm.nregs : 1) * sizeof(int64_t));
  if (vm.caps == NULL || vm.regs == NULL) abort();
  s = from;
  while (s <= len) {
    if (prog[5] >= 0) {                                /* the match must start with this byte */
      const unsigned char *q = (const unsigned char *)memchr(vm.s + s, prog[5], (size_t)(len - s));
      if (q == NULL) break;
      s = q - vm.s;
    }
    if (prog[6] && s > 0) break;                       /* ^ without the m flag: only the start of the text */
    r = fmn_ro_run(&vm, s);
    if (r != 0) { found = r > 0; break; }
    if (s == len) break;
    { const unsigned char *q = vm.s + s; fmn_us_get(&q); s = q - vm.s; }
  }
  if (r < 0) {
    free(vm.caps); free(vm.regs); free(vm.st);
    fmn_ro_exhausted(vm.status == 2 ? "backtracking stack" : "step budget");
    out = fmn_vec_new(1, 8, FMN_TAG_VEC_RAW); FMN_VEC(out)->len = 0; return out;
  }
  if (!found) { out = fmn_vec_new(1, 8, FMN_TAG_VEC_RAW); FMN_VEC(out)->len = 0; }
  else {
    int64_t *d;
    out = fmn_vec_new(n, 8, FMN_TAG_VEC_RAW); FMN_VEC(out)->len = n;
    d = (int64_t *)FMN_VEC(out)->data;
    d[0] = vm.caps[0]; d[1] = vm.caps[1];
    d[2] = fromindex + fmn_str_units_of(FMN_STR(str)->data + from, vm.caps[0] - from);
    d[3] = d[2] + fmn_str_units_of(FMN_STR(str)->data + vm.caps[0], vm.caps[1] - vm.caps[0]);
    for (i = 1; i <= groups; i++) {
      int64_t a = vm.caps[2 * i], b = vm.caps[2 * i + 1];
      if (a < 0 || b < 0) a = b = -1;
      d[2 + 2 * i] = a; d[3 + 2 * i] = b;
    }
  }
  free(vm.caps); free(vm.regs); free(vm.st);
  return out;
}

static uint8_t fmn_ro_found(fmn_ref caps) { return FMN_VEC(caps)->len > 0; }
static int64_t fmn_ro_cap(fmn_ref caps, int64_t i) { return ((const int64_t *)FMN_VEC(caps)->data)[i]; }

/* the text between two byte offsets (a negative `to`: up to the end; both are clamped) */
static fmn_ref fmn_ro_slice(fmn_ref str, int64_t from, int64_t to) {
  int64_t len = FMN_STR(str)->len;
  if (to < 0 || to > len) to = len;
  if (from < 0) from = 0;
  if (from > to) from = to;
  return fmn_str_new(FMN_STR(str)->data + from, to - from);
}

static int64_t fmn_ro_size(fmn_ref str) { return FMN_STR(str)->len; }

/* the offset after the code point at byte `at` (one more than the size if `at` is the end) */
static int64_t fmn_ro_advance(fmn_ref str, int64_t at) {
  const unsigned char *q;
  if (at >= FMN_STR(str)->len) return FMN_STR(str)->len + 1;
  q = (const unsigned char *)FMN_STR(str)->data + at;
  fmn_us_get(&q);
  return q - (const unsigned char *)FMN_STR(str)->data;
}
