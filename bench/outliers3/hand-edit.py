#!/usr/bin/env python3
"""hand-edit.py IN.c OUT.c EDIT...: the hand edits behind docs/notes/OUTLIERS-3.md, on the C that bin/elmficINTEG27b writes
(`make src/Main.fic --optimize --output=IN.c`). They rely on generated names, so on that compiler only. Diagnosis, not patches: some
drop checks that a compiler would first have to prove unneeded. Then: gcc -std=c99 -ffp-contract=off -O2 -mpopcnt OUT.c -lm

    fasta              inreverse | linebuf | linebuf table8 | nocount
    k-nucleotide       modpow2 | nochk | nochk modpow2
    nqueens_functional nqslice | nqborrow | nocount
    fannkuch-redux     fkchk | fkcopy | fkrot | fkskip; on the port of ports.patch with Word8: fk8chk
    binary-trees       btdrop | nocount | btown | btarena
    spectral-norm      snunsw | sn2 | sn2r
    repros             list-reverse r_reverse, string-of-chars r_builder, modby-power modpow2, slice-unique r_slice,
                       tree-drop r_drop | nocount, divide-lanes r_lanes
"""
import re, sys

t = open(sys.argv[1]).read()


def sub(a,b,n=1):
    global t
    assert t.count(a)==n,(t.count(a),a[:90]); t=t.replace(a,b)
def fn(hdr,new):
    """replace the definition that starts with hdr (up to the closing brace in column 0)"""
    global t
    i=t.index(hdr+' {'); j=t.index('\n}\n',i)+3; t=t[:i]+new+t[j:]
def nocount():
    global t
    a='fic_live_objects++; fic_total_allocs++;'; assert t.count(a)>=1,t.count(a); t=t.replace(a,'')
    a='fic_live_objects--;'; assert t.count(a)>=1; t=t.replace(a,'')
def modpow2():
    sub('  if (m == 0 || m == -1) return 0;\n  r = x % m;','  if (m > 0 && (m & (m - 1)) == 0) return x & (m - 1);\n  if (m == 0 || m == -1) return 0;\n  r = x % m;')
def nochk():
    # f55_at without its bounds test, and the bounds tests of the in-place Vector.set; the loop's own end test stays
    global t
    fn('static int64_t f55_at(int64_t v_i, fic_ref v_v)','static int64_t f55_at(int64_t v_i, fic_ref v_v) { return FIC_VECTOR_GET(v_v, int64_t, v_i); }\n')
    n=t.count(' && FIC_VECTOR_IN_RANGE('); t=re.sub(r' && FIC_VECTOR_IN_RANGE\((\w+), (\w+)\)','',t); print('set checks removed',n)
def inreverse():
    # List.reverse of a list of scalars that is not used again: in place when the cells are unique
    global t
    sub('      fic_ref v_rc_0 = f73_reverse(v_acc);\n      fic_drop(v_acc);\n','''      fic_ref v_rc_0;
      { fic_ref r_ = (&fic_nul0), l_ = v_acc; fic_dup(r_);
        while (l_->tag == 1u && l_->rc == 1) { fic_ref n_ = ((fic_o_cp *)l_)->r0; ((fic_o_cp *)l_)->r0 = r_; r_ = l_; l_ = n_; }
        if (l_->tag != 0u) abort();
        fic_drop(l_); v_rc_0 = r_; }
''')
def linebuf():
    # the characters of a line go to a byte buffer, not to a list (what a string builder would do)
    fn('static fic_s_ip f62_chars(fic_ref v_symbols, int64_t v_k, int64_t v_seed, fic_ref v_acc)','''static fic_s_ip f62_chars(fic_ref v_symbols, int64_t v_k, int64_t v_seed, fic_ref v_acc) {
  char b[256]; char *o = b; (void)v_acc;
  for (; v_k != 0; v_k--) {
    uint32_t c = 63;
    v_seed = f74_next(v_seed);
    if (0 <= v_seed && v_seed < FIC_VECTOR_LEN(v_symbols)) c = FIC_VECTOR_GET(v_symbols, uint32_t, v_seed);
    o += fic_us_put(o, c);
  }
  return (fic_s_ip){ v_seed, fic_str_new(b, o - b) };
}
''')
    sub('        fic_ref v_rc_2 = fic_us_from_list(v_line);\n        fic_drop(v_line);\n','        fic_ref v_rc_2 = v_line;\n')
def table8():
    # after linebuf: the table as bytes (Vector Word8)
    sub('if (0 <= v_seed && v_seed < FIC_VECTOR_LEN(v_symbols)) c = FIC_VECTOR_GET(v_symbols, uint32_t, v_seed);','if (0 <= v_seed && v_seed < FIC_VECTOR_LEN(v_symbols)) c = tab8(v_symbols)[v_seed];')
    i=t.index('static fic_s_ip f62_chars(fic_ref v_symbols, int64_t v_k, int64_t v_seed, fic_ref v_acc) {')
    globals()['t']=t[:i]+'''static const unsigned char *tab8(fic_ref v) { static fic_ref last; static unsigned char b[139968]; int64_t i;
  if (v != last) { for (i = 0; i < 139968; i++) b[i] = (unsigned char)FIC_VECTOR_GET(v, uint32_t, i); last = v; } return b; }
'''+t[i:]
def fkcopy():
    fn('static fic_ref f71_copy(int64_t v_i, fic_ref v_from, fic_ref v_to)','static fic_ref f71_copy(int64_t v_i, fic_ref v_from, fic_ref v_to) {\n  v_to = fic_vector_own(v_to, "Main.copy"); (void)v_i;\n  if (FIC_VECTOR_LEN(v_to) != FIC_VECTOR_LEN(v_from)) abort();\n  memcpy(FIC_VECTOR(v_to)->data, FIC_VECTOR(v_from)->data, (size_t)FIC_VECTOR_LEN(v_from) * 8);\n  return v_to;\n}\n')
def fkrot():
    fn('static fic_ref f82_rotate(int64_t v_i, int64_t v_r, int64_t v_first, fic_ref v_perm)','static fic_ref f82_rotate(int64_t v_i, int64_t v_r, int64_t v_first, fic_ref v_perm) {\n  int64_t *d; (void)v_i;\n  v_perm = fic_vector_own(v_perm, "Main.rotate"); d = (int64_t *)(void *)FIC_VECTOR(v_perm)->data;\n  if (v_r >= FIC_VECTOR_LEN(v_perm)) abort();\n  if (v_r == 1) { d[0] = d[1]; } else memmove(d, d + 1, (size_t)v_r * 8);\n  d[v_r] = v_first;\n  return v_perm;\n}\n')
def fkchk():
    global t
    fn('static int64_t f83_at(int64_t v_i, fic_ref v_v)','static int64_t f83_at(int64_t v_i, fic_ref v_v) { return FIC_VECTOR_GET(v_v, int64_t, v_i); }\n')
    i=t.index('/* c84 author'); 
    for f in ['reverse','copy','rotate','advance']:
        i=re.search(r'/\* c\d+ author/project:Main.%s '%f,t).start(); j=t.index('\n}\n',i); b=t[i:j]
        b=re.sub(r'if \(FIC_VECTOR_IN_RANGE\(FIC_CHECK_UNIQUE\(\w+\), \w+\)( && FIC_VECTOR_IN_RANGE\(\w+, \w+\))?\)','if (1)',b); t=t[:i]+b+t[j:]
def fkskip():
    # Haskell's test: nothing to do when the first element is 0
    sub('    fic_ref a263 = f71_copy(INT64_C(0), v_perm, v_work);\n    fic_s_ip v_rc_17 = f70_flips(INT64_C(0), a263);','    fic_s_ip v_rc_17;\n    if (f83_at(INT64_C(0), v_perm) == 0) v_rc_17 = (fic_s_ip){ 0, v_work };\n    else { fic_ref a263 = f71_copy(INT64_C(0), v_perm, v_work); v_rc_17 = f70_flips(INT64_C(0), a263); }')
def nqslice():
    # Vector.slice 0 k of a unique vector of scalars that keeps its block: only the length changes
    i=t.index('/* c57 author/project:Main.safe '); 
    a='fic_ref a146 = fic_vector_slice(INT64_C(0), a145, v_xs);'
    sub(a,'fic_ref a146; if (v_xs->rc == 1 && FIC_VECTOR(v_xs)->desc == NULL && a145 >= 0 && a145 <= FIC_VECTOR_LEN(v_xs) && FIC_VECTOR(v_xs)->cap <= 64) { FIC_VECTOR_LEN(v_xs) = a145; a146 = v_xs; } else a146 = fic_vector_slice(INT64_C(0), a145, v_xs);')
def nqborrow():
    # safe reads its vector and never copies it: a borrowed vector and a length instead of slices
    fn('static uint8_t f57_safe(int64_t v_queen, int64_t v_diag, fic_ref v_xs)','static uint8_t f57_safe(int64_t v_queen, int64_t v_diag, fic_ref v_xs) {\n  int64_t k; uint8_t r = 1;\n  for (k = FIC_VECTOR_LEN(v_xs) - 1; k >= 0; k--, v_diag++) { int64_t q = FIC_VECTOR_GET(v_xs, int64_t, k); if (v_queen == q || v_queen == q + v_diag || v_queen == q - v_diag) { r = 0; break; } }\n  fic_drop(v_xs);\n  return r;\n}\n')
def btown():
    # check takes the tree and frees each node as it reads it (one walk, not two)
    i=t.index('/* c16 author/project:Main.check ')
    globals()['t']=t[:i]+"""static int64_t own_check(fic_ref v) {
  fic_ref l, r; int64_t n;
  if (v->tag == 0u) { fic_drop(v); return 0; }
  l = ((fic_o_pp *)v)->r0; r = ((fic_o_pp *)v)->r1;
  if (v->rc == 1) fic_free_obj(v); else { fic_dup(l); fic_dup(r); fic_drop_shared(v); }
  n = 1 + own_check(l);
  return n + own_check(r);
}
"""+t[i:]
    sub('      int64_t v_rc_32 = f16_check(v_rc_31);\n      fic_drop(v_rc_31);\n','      int64_t v_rc_32 = own_check(v_rc_31);\n')
def btdrop():
    # a drop written for the type: recursion on the two fields, no dispatch on the tag, no stack in memory
    i=t.index('/* c49 author/project:Main.checkMany ')
    globals()['t']=t[:i]+"""static void drop_tree(fic_ref v) {
  while (--v->rc == 0) {
    fic_ref l, r;
    if (v->nptr == 0) { fic_free_obj(v); return; }
    l = ((fic_o_pp *)v)->r0; r = ((fic_o_pp *)v)->r1;
    fic_free_obj(v); drop_tree(l); v = r;
  }
}
"""+t[i:]
    sub('      int64_t v_rc_32 = f16_check(v_rc_31);\n      fic_drop(v_rc_31);\n','      int64_t v_rc_32 = f16_check(v_rc_31);\n      drop_tree(v_rc_31);\n')
def btarena():
    # what an arena would do (C and Rust do): nodes from a bump region, no drop, the region is reset after each tree
    i=t.index('/* c12 author/project:Main.make ')
    globals()['t']=t[:i]+"static FIC_TLS char *ar_, *ar_end;\nstatic void *ar_new(void) { char *p; if (ar_ == ar_end) { ar_ = (char *)malloc((size_t)24 << 21); ar_end = ar_ + ((size_t)24 << 21); } p = ar_; ar_ += 24; ((fic_hdr *)p)->rc = FIC_IMMORTAL; ((fic_hdr *)p)->tag = 1; ((fic_hdr *)p)->nptr = 2; ((fic_hdr *)p)->cls = 0; return p; }\n"+t[i:]
    fn_i=t.index('/* c12 author/project:Main.make '); j=t.index('\n}\n',fn_i); b=t[fn_i:j]; a='(fic_o_pp *)fic_alloc(sizeof(fic_o_pp), 1u, 2)'; assert b.count(a)==1
    globals()['t']=t[:fn_i]+b.replace(a,'(fic_o_pp *)ar_new()')+t[j:]
    sub('      fic_ref v_rc_31 = f12_make(v_depth);\n','      if (ar_ == NULL || (size_t)(ar_end - ar_) < ((size_t)24 << (v_depth + 1))) { ar_ = (char *)malloc((size_t)24 << 21); ar_end = ar_ + ((size_t)24 << 21); }\n      char *mark_ = ar_;\n      fic_ref v_rc_31 = f12_make(v_depth);\n')
    sub('      int64_t v_rc_32 = f16_check(v_rc_31);\n      fic_drop(v_rc_31);\n','      int64_t v_rc_32 = f16_check(v_rc_31);\n      ar_ = mark_;\n')
SNH='static double f70_row(uint8_t v_transposed, int64_t v_i, int64_t v_j, double v_sum, fic_ref v_u)'
def snpre():
    i=t.index('/* c70 author/project:Main.row '); globals()['t']=t[:i]+'#include <emmintrin.h>\n'+t[i:]
def snunsw():
    # the test of `transposed` taken out of the loop, no range check; still one division at a time
    fn(SNH,SNH+""" {
  int64_t n = FIC_VECTOR_LEN(v_u); const double *u = (const double *)(void *)FIC_VECTOR(v_u)->data;
  if (v_transposed) for (; v_j < n; v_j++) v_sum += f76_a(v_j, v_i) * u[v_j];
  else for (; v_j < n; v_j++) v_sum += f76_a(v_i, v_j) * u[v_j];
  return v_sum;
}
""")
def sn2():
    # two divisions at a time (SSE2, part of x86-64), the sums in the same order: the same bits
    snpre()
    fn(SNH,SNH+""" {
  int64_t n = FIC_VECTOR_LEN(v_u); const double *u = (const double *)(void *)FIC_VECTOR(v_u)->data;
  for (; v_j + 1 < n; v_j += 2) {
    int64_t s = v_i + v_j, p = s * (s + 1) / 2 + 1 + (v_transposed ? v_j : v_i), q = (s + 1) * (s + 2) / 2 + 1 + (v_transposed ? v_j + 1 : v_i);
    __m128d e = _mm_mul_pd(_mm_div_pd(_mm_set1_pd(1.0), _mm_set_pd((double)q, (double)p)), _mm_loadu_pd(u + v_j));
    v_sum += _mm_cvtsd_f64(e); v_sum += _mm_cvtsd_f64(_mm_unpackhi_pd(e, e));
  }
  for (; v_j < n; v_j++) v_sum += (v_transposed ? f76_a(v_j, v_i) : f76_a(v_i, v_j)) * u[v_j];
  return v_sum;
}
""")
def sn2r():
    # as sn2, with two running sums (the reference C does this): another order of the sums
    snpre()
    fn(SNH,SNH+""" {
  int64_t n = FIC_VECTOR_LEN(v_u); const double *u = (const double *)(void *)FIC_VECTOR(v_u)->data; __m128d a = _mm_setzero_pd();
  for (; v_j + 1 < n; v_j += 2) {
    int64_t s = v_i + v_j, p = s * (s + 1) / 2 + 1 + (v_transposed ? v_j : v_i), q = (s + 1) * (s + 2) / 2 + 1 + (v_transposed ? v_j + 1 : v_i);
    a = _mm_add_pd(a, _mm_div_pd(_mm_loadu_pd(u + v_j), _mm_set_pd((double)q, (double)p)));
  }
  v_sum += _mm_cvtsd_f64(a) + _mm_cvtsd_f64(_mm_unpackhi_pd(a, a));
  for (; v_j < n; v_j++) v_sum += (v_transposed ? f76_a(v_j, v_i) : f76_a(v_i, v_j)) * u[v_j];
  return v_sum;
}
""")
def fk8chk():
    global t
    m=re.search(r'/\* c\d+ author/project:Main.at .*?\nstatic int64_t (f\d+_at)\(',t); print(m.group(1)); i=t.index('static int64_t '+m.group(1)+'(',m.start()); j=t.index('\n}\n',i)
    t=t[:i]+'static int64_t '+m.group(1)+'(int64_t v_i, fic_ref v_v) { return FIC_VECTOR_GET(v_v, uint8_t, v_i);'+t[j:]
    for f in ['reverse','copy','rotate','advance']:
        i=re.search(r'/\* c\d+ author/project:Main.%s '%f,t).start(); j=t.index('\n}\n',i); b=t[i:j]
        b,n=re.subn(r'if \(FIC_VECTOR_IN_RANGE\(FIC_CHECK_UNIQUE\(\w+\), \w+\)( && FIC_VECTOR_IN_RANGE\(\w+, \w+\))?\)','if (1)',b); print(f,n); t=t[:i]+b+t[j:]
# ---- the repros
def r_reverse():
    # List.reverse of an owned list: the cells are turned round in place while they are unique
    cell='fic_o_ip' if 'f43_reverse(v_acc)' in t else 'fic_o_cp'
    m=re.search(r'fic_ref v_rc_2 = f\d+_reverse\(v_acc\);\n\s+fic_drop\(v_acc\);',t)
    globals()['t']=t[:m.start()]+"""fic_ref v_rc_2 = (&fic_nul0), l_ = v_acc; fic_dup(v_rc_2);
      while (l_->tag == 1u && l_->rc == 1) { fic_ref n_ = ((CELL *)l_)->r0; ((CELL *)l_)->r0 = v_rc_2; v_rc_2 = l_; l_ = n_; }
      if (l_->tag != 0u) abort();
      fic_drop(l_);""".replace('CELL',cell)+t[m.end():]
def r_builder():
    # a string builder: the characters go to a buffer, not to a list
    fn('static fic_ref f37_line(int64_t v_k, int64_t v_x, fic_ref v_acc)',"""static fic_ref f37_line(int64_t v_k, int64_t v_x, fic_ref v_acc) {
  char b[4096], *o = b; (void)v_acc;
  if (v_k > 1000) abort();
  for (; v_k != 0; v_k--) { o += fic_us_put(o, fic_us_from_code(97 + fic_modby(26, v_x))); v_x = fic_modby(139968, v_x * 3877 + 29573); }
  return fic_str_new(b, o - b);
}
""")
def r_slice():
    globals()['t'],n=re.subn(r'fic_ref (tail\d+) = fic_vector_slice\(INT64_C\(0\), (\w+), v_v\);',r'fic_ref \1; if (v_v->rc == 1 && FIC_VECTOR(v_v)->desc == NULL && FIC_VECTOR(v_v)->cap <= 64) { FIC_VECTOR_LEN(v_v) = \2; \1 = v_v; } else \1 = fic_vector_slice(INT64_C(0), \2, v_v);',t); assert n==2,n
def r_drop():
    # a drop written for the type Tree
    i=t.index('/* c20 author/project:Main.repeat ')
    globals()['t']=t[:i]+"""static void drop_tree(fic_ref v) {
  while (--v->rc == 0) {
    fic_ref l, r;
    if (v->nptr == 0) { fic_free_obj(v); return; }
    l = ((fic_ref *)(void *)(v + 1))[0]; r = ((fic_ref *)(void *)(v + 1))[1];
    fic_free_obj(v); drop_tree(l); v = r;
  }
}
"""+t[i:]
    sub('      int64_t v_rc_3 = f37_total(v_rc_2);\n      fic_drop(v_rc_2);\n','      int64_t v_rc_3 = f37_total(v_rc_2);\n      drop_tree(v_rc_2);\n')
def r_lanes():
    # two divisions at a time, the additions in the same order: the same bits
    fn('static double f39_row(int64_t v_i, int64_t v_j, double v_sum, fic_ref v_v)',"""#include <emmintrin.h>
static double f39_row(int64_t v_i, int64_t v_j, double v_sum, fic_ref v_v) {
  int64_t n = FIC_VECTOR_LEN(v_v); const double *x = (const double *)(void *)FIC_VECTOR(v_v)->data;
  for (; v_j + 1 < n; v_j += 2) {
    __m128d q = _mm_div_pd(_mm_loadu_pd(x + v_j), _mm_set_pd((double)(v_i + v_j + 1), (double)(v_i + v_j)));
    v_sum += _mm_cvtsd_f64(q); v_sum += _mm_cvtsd_f64(_mm_unpackhi_pd(q, q));
  }
  for (; v_j < n; v_j++) v_sum += x[v_j] / (double)(v_i + v_j);
  return v_sum;
}
""")
for e in sys.argv[3:]: globals()[e]()
open(sys.argv[2], 'w').write(t)
