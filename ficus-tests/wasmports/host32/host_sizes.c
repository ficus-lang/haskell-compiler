/* WEB-size2: the size caps of the host value builders (runtime/fic_ports.h) on wasm32, where size_t has 32 bits. Run against the
 * program effects3/src/E3Api.fic, compiled with -DFIC_HOST_MAIN=sizes_main (host32.py). Before the fix the caps were written
 * (size_t)1 << 48 and (size_t)1 << 40: shifts past the width of size_t, so ordinary sizes could be refused. */
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "E3Api_ports.h"

static int fails;
#define CHECK(c) do { if (!(c)) { printf("CHECK FAILED line %d (n = %lu): %s\n", __LINE__, (unsigned long)n, #c); fails++; } } while (0)

static const size_t sizes[] = { 0, 1, 255, 256, 257, 1000, 65535, 65536, 65537, 200000 };

int sizes_main(void) {
  size_t k, i, n = 0, len;
  char *p;
  fic_hv v;
  for (k = 0; k < sizeof sizes / sizeof sizes[0]; k++) {
    n = sizes[k];
    v = fic_hv_string_alloc(n, &p);
    CHECK(v != NULL);
    if (v != NULL) {
      memset(p, 'a', n);
      v = fic_hv_string_seal(v);
      CHECK(v != NULL && fic_hv_get_string(v, &len) != NULL && len == n);
      fic_hv_release(v);
    }
    v = fic_hv_array(n);
    CHECK(v != NULL);
    if (v != NULL) {
      for (i = 0; i < n; i++) fic_hv_array_set(v, i, fic_hv_int((int64_t)i));
      v = fic_hv_finish(v);
      CHECK(v != NULL && fic_hv_len(v) == n && (n == 0 || fic_hv_at(v, n - 1) != NULL));
      fic_hv_release(v);
    }
    if (n <= 1000) {                                   /* keys are compared as they are set: small objects only */
      v = fic_hv_object(n);
      CHECK(v != NULL);
      if (v != NULL) {
        for (i = 0; i < n; i++) {
          char key[24];
          int m = snprintf(key, sizeof key, "k%lu", (unsigned long)i);
          fic_hv_object_set(v, i, key, (size_t)m, fic_hv_int((int64_t)i));
        }
        v = fic_hv_finish(v);
        CHECK(v != NULL && fic_hv_len(v) == n);
        fic_hv_release(v);
      }
    }
  }
  n = SIZE_MAX;                                        /* sizes no allocation can hold are still refused, without a trap */
  CHECK(fic_hv_string_alloc(n, &p) == NULL);
  CHECK(fic_hv_array(n) == NULL);
  CHECK(fic_hv_object(n) == NULL);
  n = SIZE_MAX - 4;                                    /* the string's header and 0 byte would wrap */
  CHECK(fic_hv_string_alloc(n, &p) == NULL);
  n = SIZE_MAX / 8 + 1;                                /* n slots of 8 bytes would wrap */
  CHECK(fic_hv_array(n) == NULL);
  CHECK(fic_hv_object(n) == NULL);
  printf("sizes: checks failed: %d\n", fails);
  return fails != 0;
}
