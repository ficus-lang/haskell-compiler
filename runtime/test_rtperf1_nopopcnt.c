/* Standalone test of RT-PERF1 part 4: a program built with -mpopcnt (x86-64) asks the processor before main (fic_rt.h, a constructor) and ends
   with one sentence when it has no POPCNT. FIC_TEST_NO_POPCNT makes the answer "no": the sentence on stderr and no output of main. test.sh
   builds it only on x86-64, with -mpopcnt -DFIC_TEST_NO_POPCNT. */
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"

int main(void) {
  printf("FAIL main ran on a processor without POPCNT\n");
  return 0;
}
