#!/usr/bin/env python3
"""runtime.py MAIN.c NEW.c inline|nocount|free ... : PERF-cps experiments F and G (docs/PERF-CPS-NOTE.md), edits of the runtime in a generated main.c"""
import sys
f,t=sys.argv[1:3]; s=open(f).read()
def rep(a,b,n=1):
    global s
    assert a in s,a[:60]; s=s.replace(a,b,n)
for w in sys.argv[3:]:
    if w=='inline':
        # the pool path in line; the rest (slab, malloc, huge) out of line. With a constant size the class is computed by the C compiler
        i=s.index('static inline void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {'); j=s.index('\n}\n',i)+3
        old=s[i:j]
        s=s[:i]+old.replace('static inline void *fic_alloc(','static __attribute__((noinline,cold)) void *fic_alloc_rest(')+'''static inline __attribute__((always_inline)) void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  size_t c = (bytes + 7) >> 3; if (c < 2) c = 2;
  if (__builtin_expect(c <= FIC_MAX_CLASS, 1)) { fic_hdr *h = (fic_hdr *)fic_free_list[c];
    if (__builtin_expect(h != NULL, 1)) { fic_free_list[c] = *(void **)h;
      *(uint64_t *)h = 1u | ((uint64_t)tag << 32) | ((uint64_t)(uint8_t)nptr << 48) | ((uint64_t)c << 56);
      FIC_COUNT_ALLOC; return h; } }
  return fic_alloc_rest(bytes, tag, nptr);
}
'''+s[j:]
        rep('static void *fic_free_list[FIC_MAX_CLASS + 1];','static void *fic_free_list[FIC_MAX_CLASS + 1];\n#ifndef FIC_COUNT_ALLOC\n#define FIC_COUNT_ALLOC (fic_live_objects++, fic_total_allocs++)\n#endif')
    if w=='nocount':
        rep('static void *fic_free_list[FIC_MAX_CLASS + 1];','static void *fic_free_list[FIC_MAX_CLASS + 1];\n#define FIC_COUNT_ALLOC ((void)0)')
        rep('  fic_live_objects++; fic_total_allocs++;','')
        i=s.index('static inline void fic_free_obj(void *o) {'); s=s[:i]+s[i:].replace('  fic_live_objects--;\n','',1)
    if w=='free':
        # plain cells and closures: the fields by a switch that falls through, no loop and no stride
        rep('''    } else
    switch (o->tag) {
    case FIC_TAG_VEC_REF: {''','''    } else if ((o->tag < 0xFFC0u || o->tag == FIC_TAG_CLOSURE || o->tag == FIC_TAG_BOX) && o->nptr >= 1 && o->nptr <= 6 && FIC_KID_STRIDE(o) == sizeof(fic_ref)) {
      fic_ref *kk = (fic_ref *)(void *)(o + 1) + (o->tag == FIC_TAG_CLOSURE);
      switch (o->nptr) {
      case 6: FIC_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 5: FIC_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 4: FIC_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 3: FIC_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 2: FIC_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 1: FIC_RELEASE_CHILD(kk[0]);
      }
    } else
    switch (o->tag) {
    case FIC_TAG_VEC_REF: {''')
open(t,'w').write(s)
