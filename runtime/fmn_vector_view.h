/* fmn_vector_view.h -- H22-8 (docs/H22-DESIGN.md section 5.2, option a'): the byte and word views of a Vector, and its bit count. Needs
   fmn_vector.h. Emitted only into programs that use them (Firmiana.Mono.CGen.Program: a call of fmn_vector_view_).

   Vector.toWord64s : Vector Word8 -> Vector Word64     fmn_vector_view_words(v, inplace)
   Vector.fromWord64s : Int -> Vector Word64 -> Vector Word8     fmn_vector_view_bytes(n, v, inplace)
   Vector.countBits : Vector a -> Int     fmn_vector_view_count_bits(v)

   The two views CONSUME their vector. A vector with one owner (FMN_VECTOR_SOLE; counted programs only: without counts every rc stays 1,
   RT-PERF2) is changed in place: element size, length and capacity, nothing moves; a shared one is copied (counted in vec_copy, reported
   by FMN_WARN_COPY=1). `inplace` 0 (the compiler's FIRMIANA_NO_VECVIEW=1) always copies. The views read the data as bytes: toWord64s of n
   bytes gives ceil(n / 8) words, byte i is bits 8 * (i mod 8) up of word i / 8 (little endian, as every target: x86-64, arm64, wasm32),
   and the bytes of the last word past n are set to 0, so the word view never shows allocator garbage; there is room for them because
   every vector's data is padded to a whole number of words (FMN_VECTOR_BYTES, fmn_rt.h). fromWord64s n gives the first n bytes, n
   clamped to 0 .. 8 * length.

   C aliasing: the data is written through uint8_t * on one side and uint64_t * on the other. A character type may alias anything, so
   the compiler may not move a word access across a byte store; the views are also out of line (FMN_NOINLINE), a barrier between the
   phases as the design asks. countBits reads the words with memcpy, so it is right for any element type.

   countBits counts the one bits of the element storage: len * esize bytes, 8 at a time with the hardware count where the C compiler has
   it (fmn_sized.h's rule), a portable count for TinyC, the last part word byte by byte. Meant for vectors of Int, Bool and the sized
   integers; for a struct element the padding of the struct is counted too. */
#ifndef FMN_VECTOR_VIEW_H
#define FMN_VECTOR_VIEW_H

#if defined(__GNUC__) && !defined(__TINYC__) && (defined(__POPCNT__) || !(defined(__x86_64__) || defined(__i386__)))
static inline int fmn_vector_view_pop(uint64_t x) { return __builtin_popcountll((unsigned long long)x); }
#else
static int fmn_vector_view_pop(uint64_t x) {
  x = x - ((x >> 1) & 0x5555555555555555ull);
  x = (x & 0x3333333333333333ull) + ((x >> 2) & 0x3333333333333333ull);
  x = (x + (x >> 4)) & 0x0f0f0f0f0f0f0f0full;
  return (int)((x * 0x0101010101010101ull) >> 56);
}
#endif

/* a copy of the first nb data bytes of v (borrowed) as a new vector of esize es and length len; the bytes up to the next word are 0 */
static fmn_ref fmn_vector_view_copy(fmn_ref v, size_t nb, uint32_t es, int64_t len) {
  fmn_ref r = fmn_vector_new(len, es, NULL);
  if (nb > 0) memcpy(FMN_VECTOR(r)->data, FMN_VECTOR(v)->data, nb);
  if (nb & 7u) memset(FMN_VECTOR(r)->data + nb, 0, 8u - (nb & 7u));
  FMN_VECTOR(r)->len = len;
  FMN_STAT(fmn_n_copied++);
  return r;
}

/* Vector.toWord64s: v consumed */
static FMN_NOINLINE FMN_UNUSED fmn_ref fmn_vector_view_words(fmn_ref v, int inplace) {
  fmn_vector *p = FMN_VECTOR(v);
  size_t nb = (size_t)p->len * p->esize;
  int64_t nw = (int64_t)((nb + 7u) / 8u);
  fmn_ref r;
  if (p->desc != NULL) { fprintf(stderr, "Vector.toWord64s: a vector of references\n"); abort(); }
#ifdef FMN_RC
  if (inplace && FMN_VECTOR_SOLE(v)) {
    size_t capb = (size_t)p->cap * p->esize;
    if (nb & 7u) memset(p->data + nb, 0, 8u - (nb & 7u));       /* the padding of the last word: within FMN_VECTOR_BYTES(cap, esize) */
    p->esize = 8; p->len = nw; p->cap = (int64_t)((capb + 7u) / 8u);
    FMN_STAT(fmn_n_inplace++);
    return v;
  }
  fmn_vector_shared("toWord64s", v, NULL);
#else
  (void)inplace;
#endif
  r = fmn_vector_view_copy(v, nb, 8, nw);
  FMN_RC_DROP(v);
  return r;
}

/* Vector.fromWord64s n: v consumed */
static FMN_NOINLINE FMN_UNUSED fmn_ref fmn_vector_view_bytes(int64_t n, fmn_ref v, int inplace) {
  fmn_vector *p = FMN_VECTOR(v);
  int64_t nb = p->len * (int64_t)p->esize;
  fmn_ref r;
  if (p->desc != NULL) { fprintf(stderr, "Vector.fromWord64s: a vector of references\n"); abort(); }
  if (n < 0) n = 0;
  if (n > nb) n = nb;
#ifdef FMN_RC
  if (inplace && FMN_VECTOR_SOLE(v)) {
    p->cap = p->cap * (int64_t)p->esize; p->esize = 1; p->len = n;
    FMN_STAT(fmn_n_inplace++);
    return v;
  }
  fmn_vector_shared("fromWord64s", v, NULL);
#else
  (void)inplace;
#endif
  r = fmn_vector_view_copy(v, (size_t)n, 1, n);
  FMN_RC_DROP(v);
  return r;
}

/* Vector.countBits: v borrowed */
static FMN_UNUSED int64_t fmn_vector_view_count_bits(fmn_ref v) {
  const unsigned char *d = FMN_VECTOR(v)->data;
  size_t nb = (size_t)FMN_VECTOR(v)->len * FMN_VECTOR(v)->esize, nw = nb / 8u, i;
  int64_t c0 = 0, c1 = 0;
  uint64_t w0, w1;
  for (i = 0; i + 2 <= nw; i += 2) {
    memcpy(&w0, d + 8u * i, 8); memcpy(&w1, d + 8u * i + 8u, 8);
    c0 += fmn_vector_view_pop(w0); c1 += fmn_vector_view_pop(w1);
  }
  if (i < nw) { memcpy(&w0, d + 8u * i, 8); c0 += fmn_vector_view_pop(w0); }
  for (i = 8u * nw; i < nb; i++) c1 += fmn_vector_view_pop((uint64_t)d[i]);
  return c0 + c1;
}

#endif
