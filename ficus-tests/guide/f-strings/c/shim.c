#include <stdlib.h>
#include "fic_ffi.h"

/* upper case for the ASCII letters; the other bytes of UTF-8 stay as they are */
fic_str demo_shout(const char *p, size_t n) {
  char *buf = malloc(n + 1);
  fic_str out;
  if (buf == NULL) fic_ffi_crash("demo_shout: no memory");
  for (size_t i = 0; i < n; i++)
    buf[i] = p[i] >= 'a' && p[i] <= 'z' ? p[i] - 'a' + 'A' : p[i];
  out = fic_ffi_string(buf, n);   /* copies the bytes */
  free(buf);
  return out;
}
