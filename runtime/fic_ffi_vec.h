/* fic_ffi_vec.h: Vector arguments and results of pure externs (Ficus FFI-b, docs/FFI-DESIGN.md FFI-D2, FFI-D3). Emitted after
   runtime/fic_ffi_impl.h into every program that declares a pure extern (a shim library may build vectors although the program
   only calls its scalar externs), and into no other program.

   Element kinds are the numbers of `enum fic_el` (runtime/fic_ports_api.h, runtime/fic_ffi.h): I8 0, I16 1, I32 2, I64 3, U8 4,
   U16 5, U32 6, U64 7, F32 8, F64 9. Before G30 every Vector of fixed width numbers stores 8 bytes per element (int64_t; double for
   Float and Float32), as E3's raw vector path (runtime/fic_ports_fic.h) also assumes.

   Arguments (borrowed views): an 8 byte kind is passed as the Vector's own data; a narrow kind is narrowed into a staging buffer
   (fic_ffi_vector_stage, malloc) that the generated code frees after the call.
   Results (owned): fic_ffi_vector_alloc makes the Vector itself, n elements of 8 bytes, and gives the shim the start of its data;
   the shim writes the elements there at their natural width; the generated code then calls fic_ffi_vector_finish, which widens a
   narrow kind in place, from the last element down (element i is read before the 8 bytes at 8 i are written, and they cover no
   element below i), and checks that the vector came from fic_ffi_vector_alloc for the extern's own element kind and was returned
   once (the `spare` word holds kind + 1 until the finish). When G30 lands both paths become zero copy; the shim's API stays. */

static const unsigned char fic_ffi_el_size[10] = { 1, 2, 4, 8, 1, 2, 4, 8, 4, 8 };

fic_ref fic_ffi_vector_alloc(int elem, size_t n, void **data) {
  fic_vector *v;
  if (elem < 0 || elem > 9 || data == NULL) fic_ffi_crash("fic_ffi_vector_alloc: the element kind is not one of enum fic_el, or data is NULL");
  if (n > (size_t)(INT64_MAX / 16) || n > (SIZE_MAX - sizeof(fic_vector)) / 16u) fic_ffi_crash("fic_ffi_vector_alloc: too many elements");
  v = (fic_vector *)fic_alloc(sizeof(fic_vector) + n * 8u, FIC_TAG_VECTOR, 0);
  v->esize = 8; v->spare = (uint32_t)elem + 1u; v->len = (int64_t)n; v->cap = (int64_t)n; v->desc = NULL;
  *data = (void *)v->data;
  return &v->h;
}

/* the shim's result r (owned) as a Vector of the extern's element kind; sym names the extern in the message */
static FIC_UNUSED fic_ref fic_ffi_vector_finish(fic_ref r, int elem, const char *sym) {
  fic_vector *v = (fic_vector *)r;
  unsigned char *p;
  int64_t i, n;
  size_t w;
  if (r == NULL || r->tag != FIC_TAG_VECTOR || v->spare != (uint32_t)elem + 1u) {
    fflush(stdout);
    fprintf(stderr, "%s: the Vector result was not made by fic_ffi_vector_alloc with the element kind of the extern's type, "
                    "or was returned twice\n", sym);
    exit(1);
  }
  v->spare = 0;
  w = fic_ffi_el_size[elem];
  if (w == 8) return r;
  p = v->data; n = v->len;
  for (i = n; i-- > 0; ) {                       /* memcpy: the bytes change type in place (no aliasing assumption) */
    int64_t x = 0;
    switch (elem) {
    case 0: { int8_t s; memcpy(&s, p + (size_t)i, 1); x = s; break; }
    case 1: { int16_t s; memcpy(&s, p + (size_t)i * 2u, 2); x = s; break; }
    case 2: { int32_t s; memcpy(&s, p + (size_t)i * 4u, 4); x = s; break; }
    case 4: { uint8_t s; memcpy(&s, p + (size_t)i, 1); x = s; break; }
    case 5: { uint16_t s; memcpy(&s, p + (size_t)i * 2u, 2); x = s; break; }
    case 6: { uint32_t s; memcpy(&s, p + (size_t)i * 4u, 4); x = s; break; }
    default: { float s; double d; memcpy(&s, p + (size_t)i * 4u, 4); d = (double)s; memcpy(p + (size_t)i * 8u, &d, 8); continue; }
    }
    memcpy(p + (size_t)i * 8u, &x, 8);
  }
  return r;
}

/* the staging buffer of a narrow argument: the elements of vec (borrowed) at natural width; the caller frees it */
static FIC_UNUSED void *fic_ffi_vector_stage(fic_ref vec, int elem) {
  int64_t i, n = FIC_VECTOR(vec)->len;
  const int64_t *xi = (const int64_t *)(const void *)FIC_VECTOR(vec)->data;
  const double *xd = (const double *)(const void *)FIC_VECTOR(vec)->data;
  void *buf = malloc(n > 0 ? (size_t)n * fic_ffi_el_size[elem] : 1u);
  if (buf == NULL) { fputs("out of memory\n", stderr); exit(1); }
  switch (elem) {                                /* the values are in range: the type's invariant */
  case 0: { int8_t *o = (int8_t *)buf; for (i = 0; i < n; i++) o[i] = (int8_t)xi[i]; break; }
  case 1: { int16_t *o = (int16_t *)buf; for (i = 0; i < n; i++) o[i] = (int16_t)xi[i]; break; }
  case 2: { int32_t *o = (int32_t *)buf; for (i = 0; i < n; i++) o[i] = (int32_t)xi[i]; break; }
  case 4: { uint8_t *o = (uint8_t *)buf; for (i = 0; i < n; i++) o[i] = (uint8_t)xi[i]; break; }
  case 5: { uint16_t *o = (uint16_t *)buf; for (i = 0; i < n; i++) o[i] = (uint16_t)xi[i]; break; }
  case 6: { uint32_t *o = (uint32_t *)buf; for (i = 0; i < n; i++) o[i] = (uint32_t)xi[i]; break; }
  default: { float *o = (float *)buf; for (i = 0; i < n; i++) o[i] = (float)xd[i]; break; }   /* F32: exact */
  }
  return buf;
}
