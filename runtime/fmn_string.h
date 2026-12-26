/* a new string of n bytes that owns its text: everything but the text and `units` is set, the NUL too. Every string but a view
   (fmn_strview.h), a literal (CGen.CText) and the static strings of fmn_vdom.h is made here or by fmn_hv_string_alloc (STR-3). n is at
   most a little more than the length of a text in memory, so the size fits; a sum of lengths goes through fmn_str_alloc_sum. Not
   `inline`: GCC then places fmn_str_new itself as it did before, which is worth 3 % in a program that makes many short strings. */
static fmn_string *fmn_str_alloc(int64_t n) {
  fmn_string *s = (fmn_string *)fmn_alloc(sizeof(fmn_string) + (size_t)n + 1, FMN_TAG_STRING, 0);
  s->len = n;
  s->data = s->bytes;
  s->bytes[n] = 0;
  return s;
}
/* the same for a length that may not fit a size_t of 4 bytes (wasm32): the program stops as when the memory is used up (fmn_size) */
static fmn_string *fmn_str_alloc_sum(int64_t n) {
  (void)fmn_size(n, 1, sizeof(fmn_string) + 1);
  return fmn_str_alloc(n);
}

static fmn_ref fmn_str_new(const char *p, int64_t n) {
  fmn_string *s = fmn_str_alloc(n);
  s->units = fmn_str_units_of(p, n);
  if (n > 0) memcpy(s->bytes, p, (size_t)n);
  return &s->h;
}

/* a string whose length in UTF-16 units the caller knows */
static fmn_ref fmn_str_new_units(const char *p, int64_t n, int64_t units) {
  fmn_string *s = fmn_str_alloc(n);
  s->units = units;
  if (n > 0) memcpy(s->bytes, p, (size_t)n);
  return &s->h;
}

static fmn_ref fmn_str_append(fmn_ref a, fmn_ref b) {
  int64_t la = FMN_STR(a)->len, lb = FMN_STR(b)->len;
  fmn_string *s = fmn_str_alloc_sum(la + lb);
  s->units = FMN_STR(a)->units + FMN_STR(b)->units;
  memcpy(s->bytes, FMN_STR(a)->data, (size_t)la);
  memcpy(s->bytes + la, FMN_STR(b)->data, (size_t)lb);
  return &s->h;
}

static uint8_t fmn_str_eq(fmn_ref a, fmn_ref b) {
  return FMN_STR(a)->len == FMN_STR(b)->len && memcmp(FMN_STR(a)->data, FMN_STR(b)->data, (size_t)FMN_STR(a)->len) == 0;
}


/* order of two strings: -1, 0, 1 by code point (a byte comparison of UTF-8 gives the same order) */
static int fmn_str_cmp(fmn_ref a, fmn_ref b) {
  int64_t la = FMN_STR(a)->len, lb = FMN_STR(b)->len;
  int64_t n = la < lb ? la : lb;
  int c = memcmp(FMN_STR(a)->data, FMN_STR(b)->data, (size_t)n);
  if (c != 0) return c < 0 ? -1 : 1;
  return la < lb ? -1 : la > lb ? 1 : 0;
}
