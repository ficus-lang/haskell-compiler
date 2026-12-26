/* Standalone test of fmn_jsarray.h (no closures: initialize, map, indexedMap, foldl and foldr are tested through the
   Elm examples against Elm itself). */
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_closure.h"
#include "fmn_jsarray.h"

static void show(const char *name, fmn_ref a) {
  int64_t i;
  printf("%s [", name);
  for (i = 0; i < fmn_ja_length(a); i++) printf(i ? " %lld" : "%lld", (long long)fmn_ja_data(a)[i].i);
  printf("] tag %s\n", a->tag == FMN_TAG_VEC_RAW ? "raw" : "ref");
}

int main(void) {
  fmn_ref e = fmn_ja_empty(FMN_TAG_VEC_RAW), a = e;
  int64_t i;
  show("empty", e);
  for (i = 1; i <= 6; i++) a = fmn_ja_push(fmn_w_i(i * 10), a);
  show("pushed", a);
  show("empty unchanged", e);
  show("set 2", fmn_ja_set(2, fmn_w_i(99), a));
  show("original", a);
  show("singleton", fmn_ja_singleton(FMN_TAG_VEC_RAW, fmn_w_i(7)));
  show("slice 1 4", fmn_ja_slice(1, 4, a));
  show("slice 0 100", fmn_ja_slice(0, 100, a));
  show("slice -2 6", fmn_ja_slice(-2, 6, a));
  show("slice 2 -1", fmn_ja_slice(2, -1, a));
  show("slice 4 2", fmn_ja_slice(4, 2, a));
  show("slice -100 2", fmn_ja_slice(-100, 2, a));
  show("appendN 8", fmn_ja_appendn(8, fmn_ja_slice(0, 3, a), a));
  show("appendN 4", fmn_ja_appendn(4, fmn_ja_slice(0, 3, a), a));
  show("appendN 2", fmn_ja_appendn(2, fmn_ja_slice(0, 3, a), a));
  printf("get %lld %lld %lld\n", (long long)fmn_ja_get(0, a).i, (long long)fmn_ja_get(5, a).i, (long long)fmn_ja_get(6, a).i);
  return 0;
}
