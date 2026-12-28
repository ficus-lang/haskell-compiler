/* fmn_strgrow_us.h -- STR-4 (not emitted yet, tested by test_strgrow.c): String.cons that consumes its string. After fmn_strgrow.h. */
static fmn_ref fmn_us_cons_r(uint32_t c, fmn_ref s) {                    /* s consumed */
  fmn_ref r;
  if (FMN_STR(s)->len >= FMN_SG_MIN && fmn_sg_unique(s)) { char buf[4]; int k = fmn_us_put(buf, c); return fmn_sg_prepend(buf, k, c >= 0x10000u ? 2 : 1, s); }
  r = fmn_us_cons(c, s); fmn_drop(s);
  return r;
}
