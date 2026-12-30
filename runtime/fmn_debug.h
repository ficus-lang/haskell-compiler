/* Debug.toString of a String: quoted, with Elm's escapes */
static fmn_ref fmn_show_string(fmn_ref s) {
  int64_t i, n = FMN_STR(s)->len, o = 0;
  char *buf = (char *)malloc(fmn_size(n, 2, 3));
  fmn_ref r;
  buf[o++] = '"';
  for (i = 0; i < n; i++) {
    char c = FMN_STR(s)->data[i];
    if (c == '"' || c == '\\') { buf[o++] = '\\'; buf[o++] = c; }
    else if (c == '\n') { buf[o++] = '\\'; buf[o++] = 'n'; }
    else if (c == '\t') { buf[o++] = '\\'; buf[o++] = 't'; }
    else if (c == '\r') { buf[o++] = '\\'; buf[o++] = 'r'; }
    else if (c == '\v') { buf[o++] = '\\'; buf[o++] = 'v'; }
    else if (c == 0) { buf[o++] = '\\'; buf[o++] = '0'; }
    else buf[o++] = c;
  }
  buf[o++] = '"';
  r = fmn_str_new(buf, o);
  free(buf);
  return r;
}

/* ONCE-c (Firmiana.Mono.Once): above 0 while a later instance of a value is evaluated, which Elm evaluates once: Debug.log is silent */
#ifndef FMN_MT
static int64_t fmn_hushed = 0;
#else
static FMN_TLS int64_t fmn_hushed = 0;
#endif
/* Debug.log: `tag: value` on its own line */
static void fmn_log(fmn_ref tag, fmn_ref shown) {
  if (fmn_hushed > 0) return;
#ifndef FMN_MT
#else
  flockfile(stdout);                                                /* T1c-3: one line at a time from the workers */
#endif
  fwrite(FMN_STR(tag)->data, 1, (size_t)FMN_STR(tag)->len, stdout);
  fputs(": ", stdout);
  fwrite(FMN_STR(shown)->data, 1, (size_t)FMN_STR(shown)->len, stdout);
  fputc('\n', stdout);
#ifndef FMN_MT
#else
  funlockfile(stdout);
#endif
}
/* a log of () prints `tag: ()` as Elm does (run_all.py strips the trailing `: ()` on both sides) */
static void fmn_log_unit(fmn_ref tag) {
  if (fmn_hushed > 0) return;
#ifndef FMN_MT
#else
  flockfile(stdout);                                                /* T1c-3 */
#endif
  fwrite(FMN_STR(tag)->data, 1, (size_t)FMN_STR(tag)->len, stdout);
  fputs(": ()\n", stdout);
#ifndef FMN_MT
#else
  funlockfile(stdout);
#endif
}

/* ---- Debug.toString for every type: a growing buffer, filled by generated per type functions (CGen HShow) ---- */
typedef struct fmn_sb { char *p; int64_t n, cap; } fmn_sb;

static void fmn_sb_init(fmn_sb *b) { b->cap = 64; b->n = 0; b->p = (char *)malloc((size_t)b->cap); if (b->p == NULL) fmn_oom(); }
static void fmn_sb_putn(fmn_sb *b, const char *s, int64_t k) {
  if (b->n + k > b->cap) {
    while (b->n + k > b->cap) b->cap *= 2;
    b->p = (char *)realloc(b->p, fmn_size(b->cap, 1, 0));
    if (b->p == NULL) fmn_oom();
  }
  memcpy(b->p + b->n, s, (size_t)k);
  b->n += k;
}
static void fmn_sb_puts(fmn_sb *b, const char *s) { fmn_sb_putn(b, s, (int64_t)strlen(s)); }
static fmn_ref fmn_sb_str(fmn_sb *b) { fmn_ref r = fmn_str_new(b->p, b->n); free(b->p); b->p = NULL; return r; }

static void fmn_sb_int(fmn_sb *b, int64_t v) { fmn_ref s = fmn_str_from_int(v); fmn_sb_putn(b, FMN_STR(s)->data, FMN_STR(s)->len); FMN_RC_DROP(s); }
static void fmn_sb_float(fmn_sb *b, double v) { fmn_ref s = fmn_str_from_float(v); fmn_sb_putn(b, FMN_STR(s)->data, FMN_STR(s)->len); FMN_RC_DROP(s); }
static void fmn_sb_string(fmn_sb *b, fmn_ref s) { fmn_ref q = fmn_show_string(s); fmn_sb_putn(b, FMN_STR(q)->data, FMN_STR(q)->len); FMN_RC_DROP(q); }

/* a Char: 'x' with the escapes of Elm's addSlashes (backslash, \n \t \r \v \0 and the single quote) */
static void fmn_sb_char(fmn_sb *b, uint32_t c) {
  char u[4];
  int k;
  fmn_sb_puts(b, "'");
  if (c == '\\') fmn_sb_puts(b, "\\\\");
  else if (c == '\n') fmn_sb_puts(b, "\\n");
  else if (c == '\t') fmn_sb_puts(b, "\\t");
  else if (c == '\r') fmn_sb_puts(b, "\\r");
  else if (c == '\v') fmn_sb_puts(b, "\\v");
  else if (c == 0u) fmn_sb_puts(b, "\\0");
  else if (c == '\'') fmn_sb_puts(b, "\\'");
  else {
    if (c < 0x80u) { u[0] = (char)c; k = 1; }
    else if (c < 0x800u) { u[0] = (char)(0xC0u | (c >> 6)); u[1] = (char)(0x80u | (c & 0x3Fu)); k = 2; }
    else if (c < 0x10000u) { u[0] = (char)(0xE0u | (c >> 12)); u[1] = (char)(0x80u | ((c >> 6) & 0x3Fu)); u[2] = (char)(0x80u | (c & 0x3Fu)); k = 3; }
    else { u[0] = (char)(0xF0u | (c >> 18)); u[1] = (char)(0x80u | ((c >> 12) & 0x3Fu)); u[2] = (char)(0x80u | ((c >> 6) & 0x3Fu)); u[3] = (char)(0x80u | (c & 0x3Fu)); k = 4; }
    fmn_sb_putn(b, u, k);
  }
  fmn_sb_puts(b, "'");
}

/* the argument of a constructor that was written from `start`: in parentheses unless it starts with { ( [ < or " or has no space (Elm) */
static void fmn_sb_wrap_arg(fmn_sb *b, int64_t start) {
  char c0 = b->p[start];
  int64_t i;
  int plain = c0 == '{' || c0 == '(' || c0 == '[' || c0 == '<' || c0 == '"';
  if (!plain) { plain = 1; for (i = start; i < b->n; i++) if (b->p[i] == ' ') { plain = 0; break; } }
  if (plain) return;
  fmn_sb_putn(b, "))", 2);                     /* room for both parentheses: the opening one overwrites a copy of the first byte */
  memmove(b->p + start + 1, b->p + start, (size_t)(b->n - 2 - start));
  b->p[start] = '(';
}

/* Debug.todo: Elm's kernel throws an Error with the module, the region and the message; here the message on stderr and exit 1
   (the module and the line are not known to the runtime yet) */
static void fmn_todo(fmn_ref msg) {
  fputs("TODO\n\n", stderr);
  fwrite(FMN_STR(msg)->data, 1, (size_t)FMN_STR(msg)->len, stderr);
  fputc('\n', stderr);
  FMN_CRASHING();
  exit(1);
}
