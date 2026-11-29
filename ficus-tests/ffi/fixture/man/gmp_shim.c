/* FFI-a2 GMP trial (FFI-D8): n! with GMP, as a Ficus String. Linked against libgmp through "pkg-config": ["gmp"]. */
#include <stdint.h>
#include <string.h>
#include <gmp.h>
#include "fic_ffi.h"

fic_str fic_gmp_factorial(int64_t n)
{
  mpz_t z;
  void (*free_fn)(void *, size_t);
  char *s;
  fic_str r;
  mpz_init(z);
  mpz_fac_ui(z, (unsigned long)(n < 0 ? 0 : n));
  s = mpz_get_str(NULL, 10, z);
  r = fic_ffi_string(s, strlen(s));
  mp_get_memory_functions(NULL, NULL, &free_fn);
  free_fn(s, strlen(s) + 1);
  mpz_clear(z);
  return r;
}
