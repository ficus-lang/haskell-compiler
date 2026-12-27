/* fmn_strgrow_join.h -- STR-4 slice 3: String.join (and String.concat) that consumes its list. After fmn_strgrow.h and fmn_ustring.h.
   When one string is at least half of the result, and nothing else holds it, its cell or the cells before it, it takes the others in: they are
   written before and after its text, in its room. So `String.concat [ "(", acc, ")" ]` in a fold costs the time of the new text.
   Only the first FMN_SG_CELLS cells are searched for it: a long list of short strings (all the words of a text) is not walked once more. */
#define FMN_SG_CELLS 8
static char *fmn_us_put_str(char *o, fmn_ref x) { memcpy(o, FMN_STR(x)->data, (size_t)FMN_STR(x)->len); return o + FMN_STR(x)->len; }

static fmn_ref fmn_us_join_r(fmn_ref sep, fmn_ref list) {                /* sep borrowed */
  int64_t total = 0, front = 0, back, most = FMN_SG_MIN - 1, units = 0, sl = FMN_STR(sep)->len;
  int k = 0;
  fmn_ref p, r;
  fmn_us_cell *big = NULL;
  char *o;
  for (p = list; k < FMN_SG_CELLS && p->tag != 0u && fmn_is_unique(p); p = ((fmn_us_cell *)p)->f1, k++)
    if (FMN_STR(((fmn_us_cell *)p)->f0)->len > most) { most = FMN_STR(((fmn_us_cell *)p)->f0)->len; big = (fmn_us_cell *)p; }
  if (big == NULL) goto copy;
  for (p = list; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) {
    fmn_string *x = FMN_STR(((fmn_us_cell *)p)->f0);
    if (p != list) { total += sl; units += FMN_STR(sep)->units; }
    if (p == &big->h) front = total;
    total += x->len; units += x->units;
  }
  if (most < total - most || !fmn_sg_unique(big->f0)) goto copy;
  r = big->f0; big->f0 = fmn_nil();                  /* the string leaves the list, which is dropped whole at the end */
  back = total - front - most;
  if (front > 0) {
    r = fmn_sg_open(r, front, 0);
    FMN_STR(r)->data -= front; FMN_STR(r)->len += front;
    for (o = FMN_STR(r)->data, p = list; p != &big->h; p = ((fmn_us_cell *)p)->f1) o = fmn_us_put_str(fmn_us_put_str(o, ((fmn_us_cell *)p)->f0), sep);
  }
  if (back > 0) {
    r = fmn_sg_open(r, back, 1);
    for (o = FMN_STR(r)->data + FMN_STR(r)->len, p = big->f1; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) o = fmn_us_put_str(fmn_us_put_str(o, sep), ((fmn_us_cell *)p)->f0);
    *o = 0; FMN_STR(r)->len += back;
  }
  FMN_STR(r)->units = units;
  fmn_drop(list);
  return r;
copy:
  r = fmn_us_join(sep, list); fmn_drop(list);
  return r;
}
