/* Terminal.Gzip (T5-E1): one gzip member, as the Haskell zlib package makes it for WebHtml.gzip (compressWith
   defaultCompressParams { compressLevel = bestCompression }): deflateInit2 with level 9, Z_DEFLATED, window 15 + 16 (the gzip
   header zlib writes: no name, time 0), memory level 8, Z_DEFAULT_STRATEGY. Platform dependency: the system's zlib (-lz); the
   bytes equal the Haskell compiler's when both link the same libz. */
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#include "fic_ffi.h"

fic_ffi_vec t5_gzip(const uint8_t *a, size_t n) {
  z_stream z;
  uint8_t *out, *d;
  uLong bound;
  size_t size;
  fic_ffi_vec v;
  memset(&z, 0, sizeof z);
  if (deflateInit2(&z, 9, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY) != Z_OK) abort();
  bound = deflateBound(&z, (uLong)n);
  out = (uint8_t *)malloc(bound ? bound : 1);
  if (!out) abort();
  z.next_in = (Bytef *)a;
  z.next_out = out;
  z.avail_out = (uInt)bound;
  /* avail_in is 32 bits: feed larger input in pieces (the output does not depend on them) */
  for (;;) {
    size_t left = n - (size_t)((const uint8_t *)z.next_in - a);
    int last = left <= 0x40000000u;
    int r;
    z.avail_in = (uInt)(last ? left : 0x40000000u);
    r = deflate(&z, last ? Z_FINISH : Z_NO_FLUSH);
    if (last) { if (r != Z_STREAM_END) abort(); break; }
    if (r != Z_OK) abort();
  }
  size = (size_t)z.total_out;
  deflateEnd(&z);
  v = fic_ffi_vector_alloc(FIC_EL_U8, size, (void **)&d);
  if (size) memcpy(d, out, size);
  free(out);
  return v;
}
