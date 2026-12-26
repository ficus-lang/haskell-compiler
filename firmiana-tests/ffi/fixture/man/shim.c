/* FFI-a2 manifest cases: a shim listed in "firmiana"."c-ffi"."sources" (compiled on its own, linked by `fmn make`) */
#include <stdint.h>
#include "fmn_ffi.h"

#ifndef SHIM_FACTOR
#error "SHIM_FACTOR comes from the \"cflags\" of c-ffi"
#endif

int64_t shim_scale(int64_t x) { return SHIM_FACTOR * x; }
