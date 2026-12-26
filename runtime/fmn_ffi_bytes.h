/* fmn_ffi_bytes.h: the `Bytes` row of FFI-D2 (Firmiana IO-d, docs/FFI-DESIGN.md FFI-D2, docs/IO-DESIGN.md IO-D7). An elm/bytes `Bytes`
   argument is `const uint8_t *data, size_t len` (a borrowed view of the bytes themselves: a Bytes value is a raw vector of 1 byte
   elements, runtime/fmn_bytes.h); a result is built by fmn_ffi_bytes(p, n), which copies the n bytes into a new Bytes value.
   Emitted after runtime/fmn_ffi_impl.h into every program that declares an extern of a user's C symbol (as runtime/fmn_ffi_vec.h)
   and into the programs that use FileSystem's shims (runtime/fmn_fs.h), and into no other program. */

fmn_ref fmn_ffi_bytes(const uint8_t *p, size_t n) {
  fmn_ref v;
  if (n > (size_t)INT64_MAX) fmn_ffi_crash("fmn_ffi_bytes: too many bytes");
  v = fmn_vec_new(n < 1 ? 1 : (int64_t)n, 1, FMN_TAG_VEC_RAW);
  FMN_VEC(v)->len = (int64_t)n;
  if (n != 0) memcpy(FMN_VEC(v)->data, p, n);
  return v;
}
