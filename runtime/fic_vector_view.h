/* fic_vector_view.h -- H22-8 (docs/H22-DESIGN.md section 5.2, option a'): the byte and word views of a Vector, and its bit count. Needs
   fic_vector.h. Emitted only into programs that use them (Ficus.Mono.CGen.Program: a call of fic_vector_view_).

   Vector.toWord64s : Vector Word8 -> Vector Word64     fic_vector_view_words(v, inplace)
   Vector.fromWord64s : Int -> Vector Word64 -> Vector Word8     fic_vector_view_bytes(n, v, inplace)
   Vector.countBits : Vector a -> Int     fic_vector_view_count_bits(v)

   The two views CONSUME their vector. A vector with one owner (FIC_VECTOR_SOLE; counted programs only: without counts every rc stays 1,
   RT-PERF2) is changed in place: element size, length and capacity, nothing moves; a shared one is copied (counted in vec_copy, reported
   by FIC_WARN_COPY=1). `inplace` 0 (the compiler's FICUS_NO_VECVIEW=1) always copies. The views read the data as bytes: toWord64s of n
   bytes gives ceil(n / 8) words, byte i is bits 8 * (i mod 8) up of word i / 8 (little endian, as every target: x86-64, arm64, wasm32),
   and the bytes of the last word past n are set to 0, so the word view never shows allocator garbage; there is room for them because
   every vector's data is padded to a whole number of words (FIC_VECTOR_BYTES, fic_rt.h). fromWord64s n gives the first n bytes, n
   clamped to 0 .. 8 * length.

   C aliasing: the data is written through uint8_t * on one side and uint64_t * on the other. A character type may alias anything, so
   the compiler may not move a word access across a byte store; the views are also out of line (FIC_NOINLINE), a barrier between the
   phases as the design asks. countBits reads the words with memcpy, so it is right for any element type.

   countBits counts the one bits of the element storage: len * esize bytes, 8 at a time with the hardware count where the C compiler has
   it (fic_sized.h's rule), a portable count for TinyC, the last part word byte by byte. Meant for vectors of Int, Bool and the sized
   integers; for a struct element the padding of the struct is counted too. */
#ifndef FIC_VECTOR_VIEW_H
#define FIC_VECTOR_VIEW_H

#if defined(__GNUC__) && !defined(__TINYC__) && (defined(__POPCNT__) || !(defined(__x86_64__) || defined(__i386__)))
static inline int fic_vector_view_pop(uint64_t x) { return __builtin_popcountll((unsigned long long)x); }
#else
static int fic_vector_view_pop(uint64_t x) {
  x = x - ((x >> 1) & 0x5555555555555555ull);
  x = (x & 0x3333333333333333ull) + ((x >> 2) & 0x3333333333333333ull);
  x = (x + (x >> 4)) & 0x0f0f0f0f0f0f0f0full;
  return (int)((x * 0x0101010101010101ull) >> 56);
}
#endif

/* a copy of the first nb data bytes of v (borrowed) as a new vector of esize es and length len; the bytes up to the next word are 0 */
static fic_ref fic_vector_view_copy(fic_ref v, size_t nb, uint32_t es, int64_t len) {
  fic_ref r = fic_vector_new(len, es, NULL);
  if (nb > 0) memcpy(FIC_VECTOR(r)->data, FIC_VECTOR(v)->data, nb);
  if (nb & 7u) memset(FIC_VECTOR(r)->data + nb, 0, 8u - (nb & 7u));
  FIC_VECTOR(r)->len = len;
  FIC_STAT(fic_n_copied++);
  return r;
}

/* Vector.toWord64s: v consumed */
static FIC_NOINLINE FIC_UNUSED fic_ref fic_vector_view_words(fic_ref v, int inplace) {
  fic_vector *p = FIC_VECTOR(v);
  size_t nb = (size_t)p->len * p->esize;
  int64_t nw = (int64_t)((nb + 7u) / 8u);
  fic_ref r;
  if (p->desc != NULL) { fprintf(stderr, "Vector.toWord64s: a vector of references\n"); abort(); }
#ifdef FIC_RC
  if (inplace && FIC_VECTOR_SOLE(v)) {
    size_t capb = (size_t)p->cap * p->esize;
    if (nb & 7u) memset(p->data + nb, 0, 8u - (nb & 7u));       /* the padding of the last word: within FIC_VECTOR_BYTES(cap, esize) */
    p->esize = 8; p->len = nw; p->cap = (int64_t)((capb + 7u) / 8u);
    FIC_STAT(fic_n_inplace++);
    return v;
  }
  fic_vector_shared("toWord64s", v, NULL);
#else
  (void)inplace;
#endif
  r = fic_vector_view_copy(v, nb, 8, nw);
  FIC_RC_DROP(v);
  return r;
}

/* Vector.fromWord64s n: v consumed */
static FIC_NOINLINE FIC_UNUSED fic_ref fic_vector_view_bytes(int64_t n, fic_ref v, int inplace) {
  fic_vector *p = FIC_VECTOR(v);
  int64_t nb = p->len * (int64_t)p->esize;
  fic_ref r;
  if (p->desc != NULL) { fprintf(stderr, "Vector.fromWord64s: a vector of references\n"); abort(); }
  if (n < 0) n = 0;
  if (n > nb) n = nb;
#ifdef FIC_RC
  if (inplace && FIC_VECTOR_SOLE(v)) {
    p->cap = p->cap * (int64_t)p->esize; p->esize = 1; p->len = n;
    FIC_STAT(fic_n_inplace++);
    return v;
  }
  fic_vector_shared("fromWord64s", v, NULL);
#else
  (void)inplace;
#endif
  r = fic_vector_view_copy(v, (size_t)n, 1, n);
  FIC_RC_DROP(v);
  return r;
}

/* Vector.countBits: v borrowed */
static FIC_UNUSED int64_t fic_vector_view_count_bits(fic_ref v) {
  const unsigned char *d = FIC_VECTOR(v)->data;
  size_t nb = (size_t)FIC_VECTOR(v)->len * FIC_VECTOR(v)->esize, nw = nb / 8u, i;
  int64_t c0 = 0, c1 = 0;
  uint64_t w0, w1;
  for (i = 0; i + 2 <= nw; i += 2) {
    memcpy(&w0, d + 8u * i, 8); memcpy(&w1, d + 8u * i + 8u, 8);
    c0 += fic_vector_view_pop(w0); c1 += fic_vector_view_pop(w1);
  }
  if (i < nw) { memcpy(&w0, d + 8u * i, 8); c0 += fic_vector_view_pop(w0); }
  for (i = 8u * nw; i < nb; i++) c1 += fic_vector_view_pop((uint64_t)d[i]);
  return c0 + c1;
}

#endif
