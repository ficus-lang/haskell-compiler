/* ffi-scalar-edge: prints the C limits; expected.out = this output with each "F %a" value written as JavaScript prints it (shortest round trip; NaN, Infinity, -0 as 0). */
#include <float.h>
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
int main(void) {
  printf("%d\n%d\n%u\n%u\n%d\n%d\n%u\n%u\n", INT8_MIN, INT8_MAX, 0u, (unsigned)UINT8_MAX, INT16_MIN, INT16_MAX, 0u, (unsigned)UINT16_MAX);
  printf("%" PRId32 "\n%" PRId32 "\n%" PRIu32 "\n%" PRIu32 "\n", INT32_MIN, INT32_MAX, (uint32_t)0, UINT32_MAX);
  printf("%" PRIu64 "\n%" PRIu64 "\n%" PRId64 "\n%" PRId64 "\n", (uint64_t)0, UINT64_MAX, INT64_MIN, INT64_MAX);
  double d[] = { NAN, -0.0, INFINITY, -INFINITY, DBL_MAX, DBL_MIN * DBL_EPSILON };
  float f[] = { NAN, -0.0f, INFINITY, -INFINITY, FLT_MAX, FLT_MIN * FLT_EPSILON };
  for (int i = 0; i < 6; i++) printf("F %a\n", d[i]);
  printf("%s\n%s\n", signbit(d[1]) ? "True" : "False", signbit(d[2]) ? "True" : "False");
  for (int i = 0; i < 6; i++) printf("F %a\n", (double)f[i]);
  printf("%s\n", signbit((double)f[1]) ? "True" : "False");
  return 0;
}
