/* fmn_ffi_vec.h: Vector arguments and results of pure externs (Firmiana FFI-b, docs/FFI-DESIGN.md FFI-D2, FFI-D3). Emitted after
   runtime/fmn_ffi_impl.h into every program that declares a pure extern (a shim library may build vectors although the program
   only calls its scalar externs), and into no other program.

   Element kinds are the numbers of `enum fmn_el` (runtime/fmn_ports_api.h, runtime/fmn_ffi.h): I8 0, I16 1, I32 2, I64 3, U8 4,
   U16 5, U32 6, U64 7, F32 8, F64 9. A Vector of fixed width numbers stores its elements at their natural width (G30; before it,
   every kind took 8 bytes and the narrow ones were staged and widened here).

   Arguments (borrowed views): the Vector's own data, for every kind.
   Results (owned): fmn_ffi_vector_alloc makes the Vector itself, n elements of the kind's width, and gives the shim the start of its
   data; the shim writes the elements there; the generated code then calls fmn_ffi_vector_finish, which checks that the vector came
   from fmn_ffi_vector_alloc for the extern's own element kind and was returned once (the `spare` word holds kind + 1 until the
   finish). */

static const unsigned char fmn_ffi_el_size[10] = { 1, 2, 4, 8, 1, 2, 4, 8, 4, 8 };

fmn_ref fmn_ffi_vector_alloc(int elem, size_t n, void **data) {
  fmn_vector *v;
  if (elem < 0 || elem > 9 || data == NULL) fmn_ffi_crash("fmn_ffi_vector_alloc: the element kind is not one of enum fmn_el, or data is NULL");
  if (n > (size_t)(INT64_MAX / 16) || n > (SIZE_MAX - sizeof(fmn_vector)) / 16u) fmn_ffi_crash("fmn_ffi_vector_alloc: too many elements");
  v = (fmn_vector *)fmn_alloc(FMN_VECTOR_BYTES(n, fmn_ffi_el_size[elem]), FMN_TAG_VECTOR, 0);      /* H22-8: data padded */
  v->esize = fmn_ffi_el_size[elem]; v->spare = (uint32_t)elem + 1u; v->len = (int64_t)n; v->cap = (int64_t)n; v->desc = NULL;
  *data = (void *)v->data;
  return &v->h;
}

/* the shim's result r (owned) as a Vector of the extern's element kind; sym names the extern in the message */
static FMN_UNUSED fmn_ref fmn_ffi_vector_finish(fmn_ref r, int elem, const char *sym) {
  fmn_vector *v = (fmn_vector *)r;
  if (r == NULL || r->tag != FMN_TAG_VECTOR || v->spare != (uint32_t)elem + 1u) {
#ifndef FMN_MT
    fflush(stdout);
#else
    fmn_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
    fprintf(stderr, "%s: the Vector result was not made by fmn_ffi_vector_alloc with the element kind of the extern's type, "
                    "or was returned twice\n", sym);
    exit(1);
  }
  v->spare = 0;
  return r;
}
