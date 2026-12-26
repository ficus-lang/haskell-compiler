#include <stdint.h>
#include <stdlib.h>

int64_t t5_bench_setting(int64_t i) {
  const char *s = getenv("T5_BENCH");
  char *end;
  if (!s) return 0;
  long long first = strtoll(s, &end, 10);
  return i == 0 ? first : strtoll(end, 0, 10);
}
