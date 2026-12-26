/* RT-PERF2 4: in a program without counts (no -DFMN_RC) every count stays 1, so no cell may be taken for unique: fmn_list_reverse copies,
   and a list that is used again after the reverse is not changed (the examples of the suite run without counts first). */
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_list.h"

static fmn_ref cons(int64_t i, fmn_ref t) {
  fmn_ref c = (fmn_ref)fmn_alloc(24, 1u, 1);
  *(fmn_ref *)(void *)(c + 1) = t;
  *(int64_t *)(void *)((fmn_ref *)(void *)(c + 1) + 1) = i;
  return c;
}
static int64_t head(fmn_ref c) { return *(int64_t *)(void *)((fmn_ref *)(void *)(c + 1) + 1); }
static fmn_ref tail(fmn_ref c) { return *(fmn_ref *)(void *)(c + 1); }

int main(void) {
  int bad = 0, n, i;
  for (n = 0; n <= 6; n++) {
    fmn_ref l = fmn_nil(), r, c;
    for (i = n; i >= 1; i--) l = cons(i, l);
    r = fmn_list_reverse(l, 24, 1);
    for (c = l, i = 1; i <= n; i++, c = tail(c)) if (c->tag != 1u || head(c) != i) bad++;      /* the argument is still 1 .. n */
    if (c->tag != 0u) bad++;
    for (c = r, i = n; i >= 1; i--, c = tail(c)) if (c->tag != 1u || head(c) != i) bad++;     /* the result is n .. 1 */
    if (c->tag != 0u) bad++;
    if (n > 0 && r == l) bad++;
  }
  if (bad) { printf("FAIL no counts: %d wrong\n", bad); return 1; }
  printf("ok   List.reverse without counts copies the cells and leaves its argument\n");
  return 0;
}
