#include <stdio.h>
#include <time.h>
#include <stdlib.h>

#define I(n) (n >> 3)
#define B(n) ((I(n) << 1) + 3)
#define S(n, i) ((I(n) << 1) * (I(n) + 3) + 3 + ((n & 7) + i) * B(n))

#define MASK8(v) ((unsigned char)(1 << ((v) & 7)))

#define UNROLL(n) \
  for(; r < lmt; r += bp) { \
    cmpsts[r] |= MASK8(S(n, 0)); \
    cmpsts[r + r1] |= MASK8(S(n, 1)); \
    cmpsts[r + r2] |= MASK8(S(n, 2)); \
    cmpsts[r + r3] |= MASK8(S(n, 3)); \
    cmpsts[r + r4] |= MASK8(S(n, 4)); \
    cmpsts[r + r5] |= MASK8(S(n, 5)); \
    cmpsts[r + r6] |= MASK8(S(n, 6)); \
    cmpsts[r + r7] |= MASK8(S(n, 7)); \
  } \
  if (r >= bufbytes) break; \
  cmpsts[r] |= MASK8(S(n, 0)); \
  if (r + r1 >= bufbytes) break; \
  cmpsts[r + r1] |= MASK8(S(n, 1)); \
  if (r + r2 >= bufbytes) break; \
  cmpsts[r + r2] |= MASK8(S(n, 2)); \
  if (r + r3 >= bufbytes) break; \
  cmpsts[r + r3] |= MASK8(S(n, 3)); \
  if (r + r4 >= bufbytes) break; \
  cmpsts[r + r4] |= MASK8(S(n, 4)); \
  if (r + r5 >= bufbytes) break; \
  cmpsts[r + r5] |= MASK8(S(n, 5)); \
  if (r + r6 >= bufbytes) break; \
  cmpsts[r + r6] |= MASK8(S(n, 6)); \
  break;

#define DB(n) (n + n + 3)
#define DMASK(v) ((unsigned long long)1 << ((v) & 63))

#define DENSE(n) \
  for(; r < lmt; r += bp) { \
    cmpsts64[r] |= DMASK(0); \
    cmpsts64[r + (DB(n) >> 6)] |= DMASK(DB(n)); \
    cmpsts64[r + ((2 * DB(n)) >> 6)] |= DMASK(2 * DB(n)); \
    cmpsts64[r + ((3 * DB(n)) >> 6)] |= DMASK(3 * DB(n)); \
    cmpsts64[r + ((4 * DB(n)) >> 6)] |= DMASK(4 * DB(n)); \
    cmpsts64[r + ((5 * DB(n)) >> 6)] |= DMASK(5 * DB(n)); \
    cmpsts64[r + ((6 * DB(n)) >> 6)] |= DMASK(6 * DB(n)); \
    cmpsts64[r + ((7 * DB(n)) >> 6)] |= DMASK(7 * DB(n)); \
    cmpsts64[r + ((8 * DB(n)) >> 6)] |= DMASK(8 * DB(n)); \
    cmpsts64[r + ((9 * DB(n)) >> 6)] |= DMASK(9 * DB(n)); \
    cmpsts64[r + ((10 * DB(n)) >> 6)] |= DMASK(10 * DB(n)); \
    cmpsts64[r + ((11 * DB(n)) >> 6)] |= DMASK(11 * DB(n)); \
    cmpsts64[r + ((12 * DB(n)) >> 6)] |= DMASK(12 * DB(n)); \
    cmpsts64[r + ((13 * DB(n)) >> 6)] |= DMASK(13 * DB(n)); \
    cmpsts64[r + ((14 * DB(n)) >> 6)] |= DMASK(14 * DB(n)); \
    cmpsts64[r + ((15 * DB(n)) >> 6)] |= DMASK(15 * DB(n)); \
    cmpsts64[r + ((16 * DB(n)) >> 6)] |= DMASK(16 * DB(n)); \
    cmpsts64[r + ((17 * DB(n)) >> 6)] |= DMASK(17 * DB(n)); \
    cmpsts64[r + ((18 * DB(n)) >> 6)] |= DMASK(18 * DB(n)); \
    cmpsts64[r + ((19 * DB(n)) >> 6)] |= DMASK(19 * DB(n)); \
    cmpsts64[r + ((20 * DB(n)) >> 6)] |= DMASK(20 * DB(n)); \
    cmpsts64[r + ((21 * DB(n)) >> 6)] |= DMASK(21 * DB(n)); \
    cmpsts64[r + ((22 * DB(n)) >> 6)] |= DMASK(22 * DB(n)); \
    cmpsts64[r + ((23 * DB(n)) >> 6)] |= DMASK(23 * DB(n)); \
    cmpsts64[r + ((24 * DB(n)) >> 6)] |= DMASK(24 * DB(n)); \
    cmpsts64[r + ((25 * DB(n)) >> 6)] |= DMASK(25 * DB(n)); \
    cmpsts64[r + ((26 * DB(n)) >> 6)] |= DMASK(26 * DB(n)); \
    cmpsts64[r + ((27 * DB(n)) >> 6)] |= DMASK(27 * DB(n)); \
    cmpsts64[r + ((28 * DB(n)) >> 6)] |= DMASK(28 * DB(n)); \
    cmpsts64[r + ((29 * DB(n)) >> 6)] |= DMASK(29 * DB(n)); \
    cmpsts64[r + ((30 * DB(n)) >> 6)] |= DMASK(30 * DB(n)); \
    cmpsts64[r + ((31 * DB(n)) >> 6)] |= DMASK(31 * DB(n)); \
    cmpsts64[r + ((32 * DB(n)) >> 6)] |= DMASK(32 * DB(n)); \
    cmpsts64[r + ((33 * DB(n)) >> 6)] |= DMASK(33 * DB(n)); \
    cmpsts64[r + ((34 * DB(n)) >> 6)] |= DMASK(34 * DB(n)); \
    cmpsts64[r + ((35 * DB(n)) >> 6)] |= DMASK(35 * DB(n)); \
    cmpsts64[r + ((36 * DB(n)) >> 6)] |= DMASK(36 * DB(n)); \
    cmpsts64[r + ((37 * DB(n)) >> 6)] |= DMASK(37 * DB(n)); \
    cmpsts64[r + ((38 * DB(n)) >> 6)] |= DMASK(38 * DB(n)); \
    cmpsts64[r + ((39 * DB(n)) >> 6)] |= DMASK(39 * DB(n)); \
    cmpsts64[r + ((40 * DB(n)) >> 6)] |= DMASK(40 * DB(n)); \
    cmpsts64[r + ((41 * DB(n)) >> 6)] |= DMASK(41 * DB(n)); \
    cmpsts64[r + ((42 * DB(n)) >> 6)] |= DMASK(42 * DB(n)); \
    cmpsts64[r + ((43 * DB(n)) >> 6)] |= DMASK(43 * DB(n)); \
    cmpsts64[r + ((44 * DB(n)) >> 6)] |= DMASK(44 * DB(n)); \
    cmpsts64[r + ((45 * DB(n)) >> 6)] |= DMASK(45 * DB(n)); \
    cmpsts64[r + ((46 * DB(n)) >> 6)] |= DMASK(46 * DB(n)); \
    cmpsts64[r + ((47 * DB(n)) >> 6)] |= DMASK(47 * DB(n)); \
    cmpsts64[r + ((48 * DB(n)) >> 6)] |= DMASK(48 * DB(n)); \
    cmpsts64[r + ((49 * DB(n)) >> 6)] |= DMASK(49 * DB(n)); \
    cmpsts64[r + ((50 * DB(n)) >> 6)] |= DMASK(50 * DB(n)); \
    cmpsts64[r + ((51 * DB(n)) >> 6)] |= DMASK(51 * DB(n)); \
    cmpsts64[r + ((52 * DB(n)) >> 6)] |= DMASK(52 * DB(n)); \
    cmpsts64[r + ((53 * DB(n)) >> 6)] |= DMASK(53 * DB(n)); \
    cmpsts64[r + ((54 * DB(n)) >> 6)] |= DMASK(54 * DB(n)); \
    cmpsts64[r + ((55 * DB(n)) >> 6)] |= DMASK(55 * DB(n)); \
    cmpsts64[r + ((56 * DB(n)) >> 6)] |= DMASK(56 * DB(n)); \
    cmpsts64[r + ((57 * DB(n)) >> 6)] |= DMASK(57 * DB(n)); \
    cmpsts64[r + ((58 * DB(n)) >> 6)] |= DMASK(58 * DB(n)); \
    cmpsts64[r + ((59 * DB(n)) >> 6)] |= DMASK(59 * DB(n)); \
    cmpsts64[r + ((60 * DB(n)) >> 6)] |= DMASK(60 * DB(n)); \
    cmpsts64[r + ((61 * DB(n)) >> 6)] |= DMASK(61 * DB(n)); \
    cmpsts64[r + ((62 * DB(n)) >> 6)] |= DMASK(62 * DB(n)); \
    cmpsts64[r + ((63 * DB(n)) >> 6)] |= DMASK(63 * DB(n)); \
  } \
  break;

int primesBench(int bufbytes, int reps) {
  int bitlmt = bufbytes << 3;
  int bufwrds = bufbytes >> 3;
  unsigned long long *cmpsts64 = malloc(bufbytes);
  unsigned char *cmpsts = (unsigned char *)cmpsts64;
  for (int i = 0; i < bufwrds; ++i) cmpsts64[i] = 0;
  for (int lps = 1; lps <= reps; ++lps) {
    for (int i = 0; ; ++i) {
      int s0 = (i + i) * (i + 3) + 3;
      if (s0 >= bitlmt) break;
      if (cmpsts[i >> 3] & (1 << (i & 7))) continue;
      int bp = i + i + 3;
      if (bp > 129) { // extreme loop unrolling...
        int r = s0 >> 3;
        int r1 = ((s0 + bp) >> 3) - r;
        int r2 = ((s0 + 2 * bp) >> 3) - r;
        int r3 = ((s0 + 3 * bp) >> 3) - r;
        int r4 = ((s0 + 4 * bp) >> 3) - r;
        int r5 = ((s0 + 5 * bp) >> 3) - r;
        int r6 = ((s0 + 6 * bp) >> 3) - r;
        int r7 = ((s0 + 7 * bp) >> 3) - r;
        int lmt = bufbytes - r7;
        switch (((i & 3) << 3) + 0) {
          case 0: UNROLL(0);
          case 1: UNROLL(1);
          case 2: UNROLL(2);
          case 3: UNROLL(3);
          case 4: UNROLL(4);
          case 5: UNROLL(5);
          case 6: UNROLL(6);
          case 7: UNROLL(7);
          case 8: UNROLL(8);
          case 9: UNROLL(9);
          case 10: UNROLL(10);
          case 11: UNROLL(11);
          case 12: UNROLL(12);
          case 13: UNROLL(13);
          case 14: UNROLL(14);
          case 15: UNROLL(15);
          case 16: UNROLL(16);
          case 17: UNROLL(17);
          case 18: UNROLL(18);
          case 19: UNROLL(19);
          case 20: UNROLL(20);
          case 21: UNROLL(21);
          case 22: UNROLL(22);
          case 23: UNROLL(23);
          case 24: UNROLL(24);
          case 25: UNROLL(25);
          case 26: UNROLL(26);
          case 27: UNROLL(27);
          case 28: UNROLL(28);
          case 29: UNROLL(29);
          case 30: UNROLL(30);
          case 31: UNROLL(31);
        }
      }
      else { // dense culling...
        for(; (s0 & 63) != 0; s0 += bp)
          cmpsts64[s0 >> 6] |= (unsigned long long)1 << (s0 & 63);
        int lmt = (bufbytes >> 3) - bp;
        int r = s0 >> 6;
        switch (i) {
          case 0: DENSE(0);
          case 1: DENSE(1);
          case 2: DENSE(2);
          case 3: DENSE(3);
          case 4: DENSE(4);
          case 5: DENSE(5);
          case 6: DENSE(6);
          case 7: DENSE(7);
          case 8: DENSE(8);
          case 9: DENSE(9);
          case 10: DENSE(10);
          case 11: DENSE(11);
          case 12: DENSE(12);
          case 13: DENSE(13);
          case 14: DENSE(14);
          case 15: DENSE(15);
          case 16: DENSE(16);
          case 17: DENSE(17);
          case 18: DENSE(18);
          case 19: DENSE(19);
          case 20: DENSE(20);
          case 21: DENSE(21);
          case 22: DENSE(22);
          case 23: DENSE(23);
          case 24: DENSE(24);
          case 25: DENSE(25);
          case 26: DENSE(26);
          case 27: DENSE(27);
          case 28: DENSE(28);
          case 29: DENSE(29);
          case 30: DENSE(30);
          case 31: DENSE(31);
          case 32: DENSE(32);
          case 33: DENSE(33);
          case 34: DENSE(34);
          case 35: DENSE(35);
          case 36: DENSE(36);
          case 37: DENSE(37);
          case 38: DENSE(38);
          case 39: DENSE(39);
          case 40: DENSE(40);
          case 41: DENSE(41);
          case 42: DENSE(42);
          case 43: DENSE(43);
          case 44: DENSE(44);
          case 45: DENSE(45);
          case 46: DENSE(46);
          case 47: DENSE(47);
          case 48: DENSE(48);
          case 49: DENSE(49);
          case 50: DENSE(50);
          case 51: DENSE(51);
          case 52: DENSE(52);
          case 53: DENSE(53);
          case 54: DENSE(54);
          case 55: DENSE(55);
          case 56: DENSE(56);
          case 57: DENSE(57);
          case 58: DENSE(58);
          case 59: DENSE(59);
          case 60: DENSE(60);
          case 61: DENSE(61);
          case 62: DENSE(62);
        }
        s0 = r << 6;
        for(; s0 < bitlmt; s0 += bp)
          cmpsts[s0 >> 3] |= (unsigned char)1 << (s0 & 7);
      }
      /*
      int slmt = s0 + 8 * bp;
      for (int s = s0; s < slmt; s += bp) {
          unsigned char msk = 1 << (s & 7);
          for (int c = s >> 3; c < 16384; c += bp) cmpsts[c] |= msk;
      }
      // */
    }
  }
  int cnt = bitlmt + 1;
  for (int i = 0; i < bitlmt; ++i) cnt -= cmpsts[i >> 3] >> (i & 7) & 1;
  free(cmpsts64);
  return cnt;
}

int main() {
  int kbytes = 256;
  int numloops = 5000;
  clock_t start = clock();
  int answr = primesBench(1024 * kbytes, numloops);
  double elpsd = (double)(clock() - start) / CLOCKS_PER_SEC * 1000;
  printf("Found %d primes up to %d in %f milliseconds for %d loops.\r\n", answr, 1024 * kbytes * 16 + 1, elpsd, numloops);
  return 0;
}
