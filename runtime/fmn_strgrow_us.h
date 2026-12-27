/* fmn_strgrow_us.h -- STR-4 slice 3 (not emitted yet, tested by test_strgrow.c): String.cons, String.concat and String.join that consume their
   long operand. After fmn_strgrow.h. */
static fmn_ref fmn_us_cons_r(uint32_t c, fmn_ref s) {                    /* s consumed */
  fmn_ref r;
  if (FMN_STR(s)->len >= FMN_SG_MIN && fmn_sg_unique(s)) { char buf[4]; int k = fmn_us_put(buf, c); return fmn_sg_prepend(buf, k, c >= 0x10000u ? 2 : 1, s); }
  r = fmn_us_cons(c, s); fmn_drop(s);
  return r;
}
/* sep borrowed, list consumed. The first text takes the others in when the list and it have one owner and it is at least half of the result */
static fmn_ref fmn_us_join_l(fmn_ref sep, fmn_ref list) {
  fmn_ref r;
  if (list->tag != 0u && fmn_is_unique(list) && FMN_STR(((fmn_us_cell *)list)->f0)->len >= FMN_SG_MIN) {
    fmn_ref first = ((fmn_us_cell *)list)->f0, rest = ((fmn_us_cell *)list)->f1, p;
    int64_t need = 0, sl = FMN_STR(sep)->len;
    for (p = rest; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) need += sl + FMN_STR(((fmn_us_cell *)p)->f0)->len;
    if (need <= FMN_STR(first)->len && fmn_sg_unique(first)) {
      fmn_string *s = FMN_STR(fmn_sg_open(first, need, 1));
      char *o = s->data + s->len;
      fmn_free_shell(list);
      for (p = rest; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) {
        fmn_string *x = FMN_STR(((fmn_us_cell *)p)->f0);
        memcpy(o, FMN_STR(sep)->data, (size_t)sl); o += sl;
        memcpy(o, x->data, (size_t)x->len); o += x->len;
        s->units += FMN_STR(sep)->units + x->units;
      }
      s->len += need; s->data[s->len] = 0;
      fmn_drop(rest);
      return &s->h;
    }
  }
  r = fmn_us_join(sep, list); fmn_drop(list);
  return r;
}
