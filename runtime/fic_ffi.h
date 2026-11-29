/* fic_ffi.h: the C FFI as a shim author sees it (Ficus FFI-a1, docs/FFI-DESIGN.md FFI-D2 to FFI-D4).

   A shim is a C function whose prototype the compiler writes from the Ficus type of an `extern`:

     Int, Int8 .. Int32, Word8 .. Word64   int64_t, int8_t .. int32_t, uint8_t .. uint64_t
     Float, Float32                        double, float
     Bool                                  int (argument 0 or 1; any non zero result is True)
     Char                                  uint32_t code point (a result that is not a scalar value becomes U+FFFD)
     String argument                       const char *p, size_t n: UTF-8, borrowed for the call, not NUL terminated
     String result                         fic_str, built with fic_ffi_string (it copies, invalid UTF-8 becomes U+FFFD)

   The shim must not keep or write argument data, must be pure (the result depends only on the arguments, no observable effect),
   and must terminate. An impossible state calls fic_ffi_crash, which ends the program as Debug.todo does. */
#ifndef FIC_FFI_H
#define FIC_FFI_H
#include <stddef.h>
#include <stdint.h>

typedef struct fic_hdr *fic_str;

fic_str fic_ffi_string(const char *p, size_t n);
void fic_ffi_crash(const char *msg);

#endif
