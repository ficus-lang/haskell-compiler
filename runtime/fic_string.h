static fic_ref fic_str_new(const char *p, int64_t n) {
  fic_string *s = (fic_string *)fic_alloc(sizeof(fic_string) + (size_t)n + 1, FIC_TAG_STRING, 0);
  s->len = n;
  s->units = fic_str_units_of(p, n);
  if (n > 0) memcpy(s->data, p, (size_t)n);
  s->data[n] = 0;
  return &s->h;
}

/* a string whose length in UTF-16 units the caller knows */
static fic_ref fic_str_new_units(const char *p, int64_t n, int64_t units) {
  fic_string *s = (fic_string *)fic_alloc(sizeof(fic_string) + (size_t)n + 1, FIC_TAG_STRING, 0);
  s->len = n;
  s->units = units;
  if (n > 0) memcpy(s->data, p, (size_t)n);
  s->data[n] = 0;
  return &s->h;
}

static fic_ref fic_str_append(fic_ref a, fic_ref b) {
  int64_t la = FIC_STR(a)->len, lb = FIC_STR(b)->len;
  fic_string *s = (fic_string *)fic_alloc(fic_size(la + lb, 1, sizeof(fic_string) + 1), FIC_TAG_STRING, 0);
  s->len = la + lb;
  s->units = FIC_STR(a)->units + FIC_STR(b)->units;
  memcpy(s->data, FIC_STR(a)->data, (size_t)la);
  memcpy(s->data + la, FIC_STR(b)->data, (size_t)lb);
  s->data[la + lb] = 0;
  return &s->h;
}

static uint8_t fic_str_eq(fic_ref a, fic_ref b) {
  return FIC_STR(a)->len == FIC_STR(b)->len && memcmp(FIC_STR(a)->data, FIC_STR(b)->data, (size_t)FIC_STR(a)->len) == 0;
}


/* order of two strings: -1, 0, 1 by code point (a byte comparison of UTF-8 gives the same order) */
static int fic_str_cmp(fic_ref a, fic_ref b) {
  int64_t la = FIC_STR(a)->len, lb = FIC_STR(b)->len;
  int64_t n = la < lb ? la : lb;
  int c = memcmp(FIC_STR(a)->data, FIC_STR(b)->data, (size_t)n);
  if (c != 0) return c < 0 ? -1 : 1;
  return la < lb ? -1 : la > lb ? 1 : 0;
}
