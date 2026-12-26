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
        i=s.index('static inline void *fmn_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {'); j=s.index('\n}\n',i)+3
        old=s[i:j]
        s=s[:i]+old.replace('static inline void *fmn_alloc(','static __attribute__((noinline,cold)) void *fmn_alloc_rest(')+'''static inline __attribute__((always_inline)) void *fmn_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  size_t c = (bytes + 7) >> 3; if (c < 2) c = 2;
  if (__builtin_expect(c <= FMN_MAX_CLASS, 1)) { fmn_hdr *h = (fmn_hdr *)fmn_free_list[c];
    if (__builtin_expect(h != NULL, 1)) { fmn_free_list[c] = *(void **)h;
      *(uint64_t *)h = 1u | ((uint64_t)tag << 32) | ((uint64_t)(uint8_t)nptr << 48) | ((uint64_t)c << 56);
      FMN_COUNT_ALLOC; return h; } }
  return fmn_alloc_rest(bytes, tag, nptr);
}
'''+s[j:]
        rep('static void *fmn_free_list[FMN_MAX_CLASS + 1];','static void *fmn_free_list[FMN_MAX_CLASS + 1];\n#ifndef FMN_COUNT_ALLOC\n#define FMN_COUNT_ALLOC (fmn_live_objects++, fmn_total_allocs++)\n#endif')
    if w=='nocount':
        rep('static void *fmn_free_list[FMN_MAX_CLASS + 1];','static void *fmn_free_list[FMN_MAX_CLASS + 1];\n#define FMN_COUNT_ALLOC ((void)0)')
        rep('  fmn_live_objects++; fmn_total_allocs++;','')
        i=s.index('static inline void fmn_free_obj(void *o) {'); s=s[:i]+s[i:].replace('  fmn_live_objects--;\n','',1)
    if w=='free':
        # plain cells and closures: the fields by a switch that falls through, no loop and no stride
        rep('''    } else
    switch (o->tag) {
    case FMN_TAG_VEC_REF: {''','''    } else if ((o->tag < 0xFFC0u || o->tag == FMN_TAG_CLOSURE || o->tag == FMN_TAG_BOX) && o->nptr >= 1 && o->nptr <= 6 && FMN_KID_STRIDE(o) == sizeof(fmn_ref)) {
      fmn_ref *kk = (fmn_ref *)(void *)(o + 1) + (o->tag == FMN_TAG_CLOSURE);
      switch (o->nptr) {
      case 6: FMN_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 5: FMN_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 4: FMN_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 3: FMN_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 2: FMN_RELEASE_CHILD(kk[0]); kk++; /* fall through */
      case 1: FMN_RELEASE_CHILD(kk[0]);
      }
    } else
    switch (o->tag) {
    case FMN_TAG_VEC_REF: {''')
open(t,'w').write(s)
