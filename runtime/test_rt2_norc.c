/* RT-PERF2 4: in a program without counts (no -DFIC_RC) every count stays 1, so no cell may be taken for unique: fic_list_reverse copies,
   and a list that is used again after the reverse is not changed (the examples of the suite run without counts first). */
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#include "fic_list.h"

static fic_ref cons(int64_t i, fic_ref t) {
  fic_ref c = (fic_ref)fic_alloc(24, 1u, 1);
  *(fic_ref *)(void *)(c + 1) = t;
  *(int64_t *)(void *)((fic_ref *)(void *)(c + 1) + 1) = i;
  return c;
}
static int64_t head(fic_ref c) { return *(int64_t *)(void *)((fic_ref *)(void *)(c + 1) + 1); }
static fic_ref tail(fic_ref c) { return *(fic_ref *)(void *)(c + 1); }

int main(void) {
  int bad = 0, n, i;
  for (n = 0; n <= 6; n++) {
    fic_ref l = fic_nil(), r, c;
    for (i = n; i >= 1; i--) l = cons(i, l);
    r = fic_list_reverse(l, 24, 1);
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
