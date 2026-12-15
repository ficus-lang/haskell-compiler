#include <stdio.h>
#include <math.h>
#include <stdint.h>

#define FIC_UNREACHABLE() abort()         /* a case of Elm is exhaustive */
typedef struct fic_string { fic_hdr h; int64_t len; int64_t units; char data[]; } fic_string;   /* byte length, length in UTF-16 units (cached, STR-2) */
FIC_STATIC_ASSERT(offsetof(fic_string, data) == 24, string_data);
#define FIC_STR(r) ((fic_string *)(r))

#define FIC_SUB64(a, b) ((int64_t)((uint64_t)(a) - (uint64_t)(b)))
#define FIC_NEG64(a) ((int64_t)(0u - (uint64_t)(a)))


/* the number of UTF-16 units of n bytes of UTF-8 (STR-2): one for each byte that is not a continuation byte, and one more for the first
   byte of a four byte character (a character above U+FFFF is two units, as in JavaScript). Every character that is not ASCII has fewer
   units than bytes, so units == n says that the text is ASCII */
static int64_t fic_str_units_of(const char *p, int64_t n) {
  int64_t i, c = 0;
  for (i = 0; i < n; i++) c += (((unsigned char)p[i] & 0xC0u) != 0x80u) + ((unsigned char)p[i] >= 0xF0u);
  return c;
}
