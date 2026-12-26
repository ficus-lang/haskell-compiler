/* GMP for pidigits: the four numbers of the spigot live here, the loop is in Firmiana. */
#include <gmp.h>
#include "fmn_ffi.h"

static mpz_t num, acc, den, tmp;

int pd_init(void) {
  mpz_init_set_ui(num, 1);
  mpz_init_set_ui(acc, 0);
  mpz_init_set_ui(den, 1);
  mpz_init(tmp);
  return 0;
}

/* term k of the series; *ok is 1 when num > acc */
int pd_next(int64_t k, int64_t *ok) {
  unsigned long y = (unsigned long)(2 * k + 1);
  mpz_addmul_ui(acc, num, 2);
  mpz_mul_ui(acc, acc, y);
  mpz_mul_ui(den, den, y);
  mpz_mul_ui(num, num, (unsigned long)k);
  *ok = mpz_cmp(num, acc) > 0;
  return 0;
}

int pd_digit(int64_t nth, int64_t *ok) {
  mpz_mul_ui(tmp, num, (unsigned long)nth);
  mpz_add(tmp, tmp, acc);
  mpz_tdiv_q(tmp, tmp, den);
  *ok = (int64_t)mpz_get_ui(tmp);
  return 0;
}

int pd_eliminate(int64_t d) {
  mpz_submul_ui(acc, den, (unsigned long)d);
  mpz_mul_ui(acc, acc, 10);
  mpz_mul_ui(num, num, 10);
  return 0;
}
