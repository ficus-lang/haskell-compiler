/* fmn_strgrow.h -- STR-4 (docs/notes/STR-4.md): `++` that consumes an operand (Firmiana.Mono.Rc.StrGrow makes the calls, so only a counted
   program has them). A string with one owner whose text does not fit a pooled cell grows in place, at either end, so a string built in a loop is
   linear. Emitted after fmn_ustring.h when the program has that too (the position cache).
     A string with room: nptr 0, data != bytes. The first word of `bytes` is `cap`, the bytes between that word and the last byte of the
     object, which is kept for the NUL; the text lies anywhere in them. A string with data == bytes has no room, as before STR-4, and costs
     nothing more. Only these functions make a string with room, and only out of an operand they own.
     Only a string with count 1 changes: no view, no other owner, no other thread and no C function that was given a count can see it.
     Threads: a shared string (FMN_SHARED) never has count 1 for fmn_is_unique, so it is copied. A block above the pooled classes that moved to
     this thread is malloc's or a mapping of its own, which any thread may resize; a pooled cell that crossed has another class, and its slack is
     not used. */
#define FMN_SG_MIN 216                               /* the length from which a string may get room: just above the pooled cells (256 bytes) */
#define FMN_SG_LO(s)  ((s)->bytes + sizeof(size_t))
#define FMN_SG_CAP(s) (*(size_t *)(void *)(s)->bytes)

static int fmn_sg_unique(fmn_ref s) {                /* the count of this thread's position cache is not an owner: it lets go before the text changes */
#ifdef FMN_US_CACHE
  if (s == fmn_us_cs && FMN_SV_OWNERS(s) == 2) fmn_us_release();
#endif
  return fmn_is_unique(s);
}

/* a new string with the text of s and room before and after it */
static fmn_ref fmn_sg_new(fmn_ref s, int64_t front, int64_t back) {
  int64_t n = FMN_STR(s)->len;
  size_t cap = fmn_size(front + n + back, 1, sizeof(fmn_string) + sizeof(size_t) + 1) - sizeof(fmn_string) - sizeof(size_t) - 1;
  fmn_string *r = (fmn_string *)fmn_alloc(sizeof(fmn_string) + sizeof(size_t) + cap + 1, FMN_TAG_STRING, 0);
  FMN_SG_CAP(r) = cap;
  r->data = FMN_SG_LO(r) + front; r->len = n; r->units = FMN_STR(s)->units;
  memcpy(r->data, FMN_STR(s)->data, (size_t)n + 1);
  return &r->h;
}

/* the block of s, whose room is all at the end, with cap `cap`: realloc and mremap do not copy a long text */
static fmn_ref fmn_sg_extend(fmn_ref s, size_t cap) {
  size_t bytes = sizeof(fmn_string) + sizeof(size_t) + cap + 1;
  fmn_string *r;
#ifdef FMN_DROP_ALL
  fmn_reg_del(s);
#endif
#ifdef FMN_HUGE
  if (s->cls == FMN_HUGE_CLS) r = (fmn_string *)fmn_huge_resize(s, bytes);
  else
#endif
  r = (fmn_string *)realloc(s, bytes);
  if (r == NULL) fmn_oom();
#ifdef FMN_DROP_ALL
  fmn_reg_add(r);
#endif
#ifndef FMN_MT
#else
  FMN_MT_OWN_REALLOC(s, &r->h);                      /* T1c-2 (FMN_CHECK): the domain goes with the block (fmn_mt_owner.h) */
#endif
  FMN_SG_CAP(r) = cap; r->data = FMN_SG_LO(r);
  return &r->h;
}

/* s is consumed: a string with the same text that has count 1 and room for `need` more bytes at its start or its end */
static fmn_ref fmn_sg_open(fmn_ref s, int64_t need, int at_end) {
  int64_t n = FMN_STR(s)->len, want = n + need, front, back, all;
  fmn_ref r;
  if (s->nptr != 0) {                                /* a view and its text with one owner each: the text is cut down to the view, unless the view
                                                        is less than a quarter of the block: `right 300 text ++ ""` must let the text go (STR-3, limit 3) */
    fmn_ref p = FMN_STRVIEW(s)->parent;
    if (FMN_STR(p)->data == FMN_STR(p)->bytes || (size_t)n < FMN_SG_CAP(FMN_STR(p)) / 4 || !fmn_sg_unique(p)) goto fresh;
    FMN_STR(p)->data = FMN_STR(s)->data; FMN_STR(p)->len = n; FMN_STR(p)->units = FMN_STR(s)->units;
    fmn_free_shell(s); s = p;
  }
  if (FMN_STR(s)->data != FMN_STR(s)->bytes) {
    front = FMN_STR(s)->data - FMN_SG_LO(FMN_STR(s)); back = (int64_t)FMN_SG_CAP(FMN_STR(s)) - front - n; all = front + back;
    if ((at_end ? back : front) >= need) return s;
    if (all >= n / 2 + 2 * need) {                   /* enough room, but at the other end: the text goes to the middle; the next move is n/4 bytes away.
                                                        A new block has more room than this, so a loop at both ends slides once for each block */
      char *d = FMN_SG_LO(FMN_STR(s)) + (at_end ? (all - need) / 2 : (all - need) / 2 + need);
      memmove(d, FMN_STR(s)->data, (size_t)n + 1); FMN_STR(s)->data = d;
      return s;
    }
#ifdef FMN_HUGE
    if (at_end && front == 0 && (s->cls == FMN_HUGE_CLS || (s->cls == 0 && sizeof(fmn_string) + sizeof(size_t) + (size_t)(n + want) + 1 < FMN_HUGE_MIN)))
#else
    if (at_end && front == 0 && s->cls == 0)         /* a block that crossed to another thread has another class: a new block */
#endif
      return fmn_sg_extend(s, fmn_size(n + want, 1, sizeof(fmn_string) + sizeof(size_t) + 1) - sizeof(fmn_string) - sizeof(size_t) - 1);
  }
fresh:                                               /* room for the text once more, at the end that asks */
  r = fmn_sg_new(s, at_end ? 0 : want, at_end ? want : 0);
  fmn_drop(s);
  return r;
}

static FMN_NOINLINE fmn_ref fmn_sg_append(fmn_ref a, fmn_ref b) {        /* a consumed */
  int64_t n = FMN_STR(b)->len;
  fmn_string *s;
  if (!fmn_sg_unique(a)) { fmn_ref r = fmn_str_append(a, b); fmn_drop(a); return r; }
  s = FMN_STR(fmn_sg_open(a, n, 1));
  memcpy(s->data + s->len, FMN_STR(b)->data, (size_t)n);
  s->len += n; s->units += FMN_STR(b)->units; s->data[s->len] = 0;
  return &s->h;
}
static FMN_NOINLINE fmn_ref fmn_sg_prepend(const char *p, int64_t n, int64_t units, fmn_ref b) {        /* b consumed and unique */
  fmn_string *s = FMN_STR(fmn_sg_open(b, n, 0));
  s->data -= n; s->len += n; s->units += units;
  memcpy(s->data, p, (size_t)n);
  return &s->h;
}
/* a text p and a view v of it, both consumed: p ++ v (at_end) or v ++ p. The view ends where p ends; it goes first, so that p can grow */
static FMN_NOINLINE fmn_ref fmn_sg_overlap(fmn_ref p, fmn_ref v, int at_end) {
  int64_t k = FMN_STR(v)->len, units = FMN_STR(v)->units + FMN_STR(p)->units, n = FMN_STR(p)->len;
  fmn_string *s;
  fmn_drop(v);
  if (fmn_sg_unique(p)) {
    s = FMN_STR(fmn_sg_open(p, k, at_end));
    if (!at_end) s->data -= k;
    memcpy(at_end ? s->data + n : s->data, s->data + (at_end ? n : n + k) - k, (size_t)k);
    s->len = n + k;
  }
  else {
    s = fmn_str_alloc_sum(n + k);
    memcpy(at_end ? s->data : s->data + k, FMN_STR(p)->data, (size_t)n);
    memcpy(at_end ? s->data + n : s->data, FMN_STR(p)->data + n - k, (size_t)k);
    fmn_drop(p);
  }
  s->units = units; s->data[n + k] = 0;
  return &s->h;
}

/* a short text in a pooled cell: the bytes left over in the cell (none in a view, a literal, a cell that crossed, a block from malloc: class 0 and 1) */
#define FMN_SG_FITS(a, n) (fmn_is_unique(a) && (a)->nptr == 0 && (unsigned)(a)->cls - 2u <= FMN_MAX_CLASS - 2u \
                           && sizeof(fmn_string) + (size_t)(n) + 1 <= (size_t)(a)->cls * 8)

/* a ++ b. _l consumes a, _r consumes b, _lr both; what is not consumed is borrowed, and has a count of its own: it is never the consumed one */
static fmn_ref fmn_str_append_l(fmn_ref a, fmn_ref b) {
  int64_t la = FMN_STR(a)->len, lb = FMN_STR(b)->len;
  fmn_ref r;
  if (FMN_SG_FITS(a, la + lb)) {
    char *d = FMN_STR(a)->bytes + la;
    memcpy(d, FMN_STR(b)->data, (size_t)lb); d[lb] = 0;
    FMN_STR(a)->len = la + lb; FMN_STR(a)->units += FMN_STR(b)->units;
    return a;
  }
  if (la >= FMN_SG_MIN) return fmn_sg_append(a, b);
  r = fmn_str_append(a, b); fmn_drop(a);
  return r;
}
static fmn_ref fmn_str_append_r(fmn_ref a, fmn_ref b) {
  fmn_ref r;
  if (FMN_STR(b)->len >= FMN_SG_MIN && fmn_sg_unique(b)) return fmn_sg_prepend(FMN_STR(a)->data, FMN_STR(a)->len, FMN_STR(a)->units, b);
  r = fmn_str_append(a, b); fmn_drop(b);
  return r;
}
static fmn_ref fmn_str_append_lr(fmn_ref a, fmn_ref b) {
  fmn_ref r;
  int64_t la = FMN_STR(a)->len, lb = FMN_STR(b)->len;
  if (la >= FMN_SG_MIN && lb >= FMN_SG_MIN) {
    if (b->nptr != 0 && FMN_STRVIEW(b)->parent == a) return fmn_sg_overlap(a, b, 1);
    if (a->nptr != 0 && FMN_STRVIEW(a)->parent == b) return fmn_sg_overlap(b, a, 0);
  }
  if (la >= lb) { r = fmn_str_append_l(a, b); fmn_drop(b); }
  else { r = fmn_str_append_r(a, b); fmn_drop(a); }
  return r;
}
