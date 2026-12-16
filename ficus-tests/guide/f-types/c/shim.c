#include "fic_ffi.h"

/* Maybe Int: return 0 for Just (set *o), anything else for Nothing */
int demo_isqrt(int64_t n, int64_t *o) {
  int64_t r = 0;
  if (n < 0) return 1;
  while ((r + 1) * (r + 1) <= n) r++;
  *o = r;
  return 0;
}

/* a tuple: one out pointer for each part */
void demo_divmod(int64_t a, int64_t b, int64_t *q, int64_t *r) {
  *q = b == 0 ? 0 : a / b;
  *r = b == 0 ? 0 : a % b;
}

/* a Vector argument: a pointer and a length, read only */
double demo_sum(const double *data, size_t len) {
  double total = 0;
  for (size_t i = 0; i < len; i++) total += data[i];
  return total;
}

/* a Vector result: allocate it, fill it, return it */
fic_ffi_vec demo_squares(int64_t n) {
  int64_t *out;
  fic_ffi_vec v;
  if (n < 0) fic_ffi_crash("demo_squares: negative length");
  v = fic_ffi_vector_alloc(FIC_EL_I64, (size_t)n, (void **)&out);
  for (int64_t i = 0; i < n; i++) out[i] = i * i;
  return v;
}
