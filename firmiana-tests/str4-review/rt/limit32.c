/* limit32.c -- REV-4 (docs/notes/STR-4-REVIEW.md, finding 2): sizes near the limit of a 4 byte size_t (wasm32).
   `a ++ b` that consumes a asks for room for a once more: 2 * len(a) + len(b) bytes, where a copy asks for len(a) + len(b). Two texts of
   1.43 GB fit a memory of 4 GB; the new block does not. The program must stop with "out of memory"; in the last 7 sizes below 4 GB
   fmn_alloc wraps to a cell of 16 bytes and the text is written over the heap (the finding of REV-3, reached here with less text).
     limit32 TOTAL      TOTAL = 2 * len(a) + len(b); prints `ok` when the append returned the right text
   Built for wasm32 by rt/run.sh; on a 64 bit machine it only shows that the append is right. */
#define FMN_COUNT_OBJECTS 1
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_string.h"
#include "fmn_num.h"
#include "fmn_format.h"
#include "fmn_closure.h"
#include "fmn_case.h"
#include "fmn_strview.h"
#include "fmn_ustring.h"
#include "fmn_strgrow.h"
#include "fmn_strgrow_join.h"

int main(int argc, char **argv) {
  int64_t total = argc > 1 ? strtoll(argv[1], NULL, 10) : 3000, n = total / 3, need = total - 2 * n, i;
  fmn_string *a = fmn_str_alloc(n), *b = fmn_str_alloc(need);
  fmn_ref canary[64], r;
  int bad = 0;
  memset(a->data, 'a', (size_t)n); a->units = n; memset(b->data, 'b', (size_t)need); b->units = need;
  for (i = 0; i < 64; i++) canary[i] = fmn_str_new("canary-canary-canary", 20);
  printf("size_t %d bytes, a %lld, b %lld, the block asked for: %lld + %d\n", (int)sizeof(size_t), (long long)n, (long long)need, (long long)total, (int)(sizeof(fmn_string) + sizeof(size_t) + 1));
  fflush(stdout);
  r = fmn_str_append_l(&a->h, &b->h);
  if (FMN_STR(r)->len != n + need || FMN_STR(r)->data[0] != 'a' || FMN_STR(r)->data[n - 1] != 'a' || FMN_STR(r)->data[n] != 'b' || FMN_STR(r)->data[n + need - 1] != 'b' || FMN_STR(r)->data[n + need] != 0) bad = 1;
  for (i = 0; i < 64; i++) if (memcmp(FMN_STR(canary[i])->data, "canary-canary-canary", 21) != 0) bad = 2;
  if (FMN_STR(&b->h)->data[0] != 'b' || FMN_STR(&b->h)->len != need) bad = 3;
  printf(bad ? "WRONG %d: the append wrote over live memory\n" : "ok\n", bad);
  return bad;
}
