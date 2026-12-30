/* ALLOC-FIX: every way of the allocator to a full memory, and sizes that do not fit. Each must flush stdout, say "Firmiana: out of memory" and end with exit code 1.
 * The argument names the way; the caller limits the memory (gate.py). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define FMN_RC 1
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
#include "fmn_url.h"
#include "fmn_vector.h"
/* a string of which only the length is there: the size of the buffer must be refused before the text is read */
static fmn_ref text(int64_t n) { static fmn_string s; s.h.rc = 1; s.h.tag = FMN_TAG_STRING; s.len = s.units = n; s.data = s.bytes; return &s.h; }
int main(int argc, char **argv) {
  const char *m = argc > 1 ? argv[1] : "";
  int64_t i, big = argc > 2 ? strtoll(argv[2], NULL, 10) : 0;
  printf("before "); /* no newline: only the flush brings it out */
  if (!strcmp(m, "cells")) for (;;) memset((fmn_ref)fmn_alloc(256, 1, 0) + 1, 1, 248);
  if (!strcmp(m, "malloc")) for (;;) (void)*(volatile char *)fmn_alloc(100000, 1, 0);
  if (!strcmp(m, "huge")) for (;;) (void)*(volatile char *)fmn_alloc((size_t)5 << 20, 1, 0);
  if (!strcmp(m, "push")) {                              /* realloc of a malloc'd block, when the rest is used up */
    fmn_ref v = fmn_vector_new(1000, 8, NULL); void *volatile q;
    while ((q = malloc(65536)) != NULL) { }
    (void)fmn_vector_regrow(v, 100000);
  }
  if (!strcmp(m, "scratch")) {                           /* a buffer of the runtime, not an object (STOP-1: these called abort without a message) */
    void *volatile q;
    while ((q = malloc(65536)) != NULL) { }
    (void)fmn_url_decode(text(1 << 20));
  }
  if (!strcmp(m, "grow")) { fmn_ref v = fmn_vector_new(300000, 8, NULL); for (i = 600000;; i *= 2) v = fmn_vector_regrow(v, i); }     /* mremap of a huge one */
  if (!strcmp(m, "dstack")) for (;;) fmn_dpush(text(0));
  if (!strcmp(m, "vector")) (void)fmn_vector_new(INT64_MAX / 16, 8, NULL);
  if (!strcmp(m, "regrow")) (void)fmn_vector_regrow(fmn_vector_new(1000, 8, NULL), INT64_MAX / 16);
  if (!strcmp(m, "split")) (void)fmn_us_split(fmn_str_new(",", 1), text(big));
  if (!strcmp(m, "lines")) (void)fmn_us_lines(text(big));
  if (!strcmp(m, "indexes")) (void)fmn_us_indexes(fmn_str_new(",", 1), text(big));
  if (!strcmp(m, "encode")) (void)fmn_url_encode(text(big));
  printf("not stopped\n");
  return 0;
}
