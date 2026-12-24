/* Standalone test of RT-PERF1 part 4: fic_sz_popcount (the builtin on gcc and clang where the build has POPCNT, aarch64 and wasm32 included; the
   code of before on x86 without -mpopcnt and on TinyC) gives the bit count of every kind of 64 bit value. The oracle counts bit by bit. test.sh
   builds it plain and, on x86-64, with -mpopcnt: the output is the same. The popCount of every sized type goes through it. */
#include <stdio.h>
#include <stdint.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#include "fic_string.h"
#include "fic_num.h"
#include "fic_format.h"
#include "fic_debug.h"
#include "fic_sized.h"

static uint64_t rng = 88172645463325252ull;
static uint64_t next(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng; }
static int slow(uint64_t x) { int c = 0; while (x) { c += (int)(x & 1u); x >>= 1; } return c; }

int main(void) {
  long checks = 0, bad = 0, i;
  int b;
  uint64_t vals[] = { 0, 1, 2, 3, 0xFFull, 0x100ull, 0x7FFFFFFFull, 0x80000000ull, 0xFFFFFFFFull, 0x100000000ull, 0x7FFFFFFFFFFFFFFFull,
                      0x8000000000000000ull, 0xFFFFFFFFFFFFFFFFull, 0xAAAAAAAAAAAAAAAAull, 0x5555555555555555ull, 0x0123456789ABCDEFull };
  for (i = 0; i < (long)(sizeof vals / sizeof vals[0]); i++) { checks++; if (fic_sz_popcount(vals[i]) != slow(vals[i])) { bad++; printf("MISMATCH %llx\n", (unsigned long long)vals[i]); } }
  for (b = 0; b < 64; b++) {                       /* one bit, all bits below, a run of 7 */
    uint64_t one = (uint64_t)1 << b, below = one - 1, run = (uint64_t)0x7F << (b > 57 ? 57 : b);
    checks += 3;
    if (fic_sz_popcount(one) != 1 || fic_sz_popcount(below) != b || fic_sz_popcount(run) != 7) { bad++; printf("MISMATCH bit %d\n", b); }
  }
  for (i = 0; i < 2000000; i++) { uint64_t x = next(); if (i & 1) x &= next(); if (i & 2) x |= next() & next(); checks++; if (fic_sz_popcount(x) != slow(x)) { bad++; printf("MISMATCH %llx\n", (unsigned long long)x); } }
  for (i = 0; i < 100000; i++) {                   /* the sized kernels: Int8 to Int64, Word8 to Word64 on the value's own width */
    uint64_t x = next();
    checks += 3;
    if (fic_sz_u64_popcount((int64_t)x) != slow(x)) bad++;
    if (fic_sz_i32_popcount((int64_t)(int32_t)x) != slow(x & 0xFFFFFFFFull)) bad++;
    if (fic_sz_u8_popcount((int64_t)(uint8_t)x) != slow(x & 0xFFull)) bad++;
  }
  printf("%s\n", bad == 0 ? "ok   fic_sz_popcount equals a bit by bit count" : "FAIL fic_sz_popcount");
  (void)checks;
  return bad != 0;
}
