#include <stdint.h>

static int64_t count;

int64_t t5_tick(int64_t n) { count++; return n; }

int64_t t5_ticks(int64_t which) { (void)which; return count; }
