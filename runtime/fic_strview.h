/* fic_strview.h -- STR-3 (docs/notes/STR-3.md): suffix views. The rest of a long string is a small object that points into the text of
   the string that owns it (fic_strview, fic_rt.h), so a loop that cuts one character off at each step is linear. Used by
   String.slice to the end (dropLeft, right), trimLeft, trim and trimRight that cut nothing at the right, and uncons (fic_ustring.h, which is
   emitted after this file).
     - only a suffix is a view, so the NUL after the text is the parent's own;
     - the parent always owns its text: a view of a view takes the parent of the first. So a release goes one level down, no deeper;
     - below FIC_SV_MIN bytes the rest is copied: such a string fits the pool, and copying it costs less than the count on the parent. */
#define FIC_SV_MIN 256

/* the number of references to r; for a string that other threads hold too, without its flag (a static or sticky one: 2^30 or more) */
#ifndef FIC_MT
#define FIC_SV_OWNERS(r) ((r)->rc)
#else
#define FIC_SV_OWNERS(r) (FIC_RC_READ(r) & ~FIC_SHARED)
#endif

/* the rest of s from its byte `from` on, which must be the start of a character or the end of s; `units` is its length in UTF-16 units.
   s is borrowed, the result owned */
static fic_ref fic_sv_suffix(fic_ref s, int64_t from, int64_t units) {
  int64_t n = FIC_STR(s)->len - from, spent = 0;
  char *d = FIC_STR(s)->data + from;
  fic_ref v;
  if (n < FIC_SV_MIN) return fic_str_new_units(d, n, units);
  v = (fic_ref)fic_alloc(sizeof(fic_strview), FIC_TAG_STRING, 1);
  FIC_STR(v)->len = n; FIC_STR(v)->units = units; FIC_STR(v)->data = d;
  if (s->nptr != 0) { spent = FIC_STRVIEW(s)->spent; s = FIC_STRVIEW(s)->parent; }
  FIC_RC_DUP(s);
  FIC_STRVIEW(v)->parent = s; FIC_STRVIEW(v)->spent = spent;
  return v;
}

/* The copy rule, for uncons only: 1 when the rest of the view s (n bytes) should be a copy, because s is the last holder of a text more
   than four times as large. `cached`: the position cache holds a count on the parent too. A slice must not use the rule: in a loop over
   `String.dropLeft pos src` every step of the last quarter would copy.
   `spent` bounds the copies where the program throws the rest away and goes on from s (`uncons s`, then `dropLeft 1 s`): the bytes
   copied so far on the way to this view; a view made from s takes them over. Only the last view of a text copies, so all copies out of
   one text are at most its length together. s has count 1 and only this thread holds it, so the field may be written.
   Without counts nothing is ever freed, so a copy would save nothing. */
#ifdef FIC_RC
static int fic_sv_copies(fic_ref s, int64_t n, int cached) {
  fic_strview *v = FIC_STRVIEW(s);
  int64_t whole = FIC_STR(v->parent)->len;
  if (n >= whole / 4 || !fic_is_unique(s) || FIC_SV_OWNERS(v->parent) != (cached ? 2u : 1u) || v->spent + n > whole) return 0;
  v->spent += n;
  return 1;
}
#endif
