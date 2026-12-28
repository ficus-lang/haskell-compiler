/* REV-3 finding 1, ALLOC-FIX: with a 4 byte size_t the class computation of fmn_alloc, (bytes + 7) >> 3, wrapped for the last 7 sizes: a
 * 16 byte cell for a 4 GB string, because fmn_size let them through. wasm32 (clang --target=wasm32-wasip1). The argument: how many bytes less
 * than 4 GB the text has, as in Join32.fmn (fmn_str_alloc_sum adds 33). It must end with "out of memory", never print. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define FMN_RC 1
#include "fmn_rt.h"
#include "fmn_pool.h"
int main(int argc, char **argv) {
  size_t bytes = fmn_size(4294967296ll - (argc > 1 ? atoi(argv[1]) : 40), 1, 33);
  fmn_ref volatile o = (fmn_ref)fmn_alloc(bytes, FMN_TAG_VEC_RAW, 0);      /* volatile: clang drops a malloc that nobody uses */
  printf("asked for %zu bytes: class %u\n", bytes, o->cls);
  return 0;
}
