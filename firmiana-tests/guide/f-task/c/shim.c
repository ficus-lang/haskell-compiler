#include <stdlib.h>
#include <string.h>
#include "fmn_ffi.h"

/* 0: succeed with *ok. 1: fail with *err */
int demo_getenv(const char *p, size_t n, fmn_str *ok, fmn_str *err) {
  char name[256];
  const char *value;
  if (n >= sizeof name) { *err = fmn_ffi_string("name too long", 13); return 1; }
  memcpy(name, p, n);
  name[n] = 0;   /* a String argument has no NUL of its own */
  value = getenv(name);
  if (value == NULL) { *err = fmn_ffi_string("not set", 7); return 1; }
  *ok = fmn_ffi_string(value, strlen(value));
  return 0;
}
