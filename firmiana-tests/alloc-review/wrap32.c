/* REV-3 finding: with a 4 byte size_t the class computation of fmn_alloc, (bytes + 7) >> 3, wraps for the last 7 sizes: a 16 byte cell
 * for a 4 GB string. fmn_size lets them through. wasm32 (clang --target=wasm32-wasip1) or -m32. Runs until the copy leaves the memory. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define FMN_RC 1
#include "fmn_rt.h"
#include "fmn_pool.h"
int main(void) {
  size_t bytes = fmn_size(4294967256ll, 1, 33);                       /* what fmn_str_alloc_sum asks for a text of 4294967256 bytes */
  fmn_ref o = (fmn_ref)fmn_alloc(bytes, FMN_TAG_VEC_RAW, 0), next = (fmn_ref)fmn_alloc(16, 1, 0);
  printf("asked for %zu bytes: class %u, the next cell is %d bytes further\n", bytes, o->cls, (int)((char *)next - (char *)o));
  return o->cls != 0;
}
