/* REV-3: a full memory. Cells of mixed classes until the system has no more (ulimit -v, or --max-memory on wasm32): the pool calls abort without a
 * message. At exit from the atexit-free path nothing is printed, so the program prints its count as it goes: MB of cells handed out, and slabs. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define FMN_RC 1
#include "fmn_rt.h"
#include "fmn_pool.h"
int main(void) {
  size_t n = 0, last = 0; fmn_ref l = NULL; unsigned c = 2;
  for (;;) { l = (fmn_ref)fmn_alloc(c * 8, 1, 0); memset(l + 1, 1, c * 8 - 8); n += c * 8; c = c == 32 ? 2 : c + 1;
    if (n - last >= (8u << 20)) { last = n; fprintf(stderr, "%zu ", n >> 20); } }
}
