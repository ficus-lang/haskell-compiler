/* fic_ffi.h: the C FFI as a shim author sees it (Ficus FFI-a1, docs/FFI-DESIGN.md FFI-D2 to FFI-D4).

   A shim is a C function whose prototype the compiler writes from the Ficus type of an `extern`:

     Int, Int8 .. Int32, Word8 .. Word64   int64_t, int8_t .. int32_t, uint8_t .. uint64_t
     Float, Float32                        double, float
     Bool                                  int (argument 0 or 1; any non zero result is True)
     Char                                  uint32_t code point (a result that is not a scalar value becomes U+FFFD)
     String argument                       const char *p, size_t n: UTF-8, borrowed for the call, not NUL terminated
     String result                         fic_str, built with fic_ffi_string (it copies, invalid UTF-8 becomes U+FFFD)

   The shim must not keep or write argument data, must be pure (the result depends only on the arguments, no observable effect),
   and must terminate. An impossible state calls fic_ffi_crash, which ends the program as Debug.todo does.

   FFI-e1 (FFI-D6): `extern task "sym" f : A -> Task E V` binds a synchronous shim that may have effects; it is called when the task
   runs, once per run, inside a step of the scheduler:

     int sym(<arguments as above>, V *ok, E *err);     0 = succeed with *ok, any other value = fail with *err

   V and E are mapped as results above (a String is a fic_str built with fic_ffi_string); the `ok` parameter is left out for a value
   of type (), the `err` parameter for an error of type Never (a failure then ends the program). The shim must not call
   fic_port_send or fic_port_send_json (FFI-D7: debug builds end the program with a message; release builds, -DNDEBUG, do not
   check). It blocks every process while it runs. */
#ifndef FIC_FFI_H
#define FIC_FFI_H
#include <stddef.h>
#include <stdint.h>

typedef struct fic_hdr *fic_str;

fic_str fic_ffi_string(const char *p, size_t n);
void fic_ffi_crash(const char *msg);

#endif
