"""WASM-SIZE (docs/notes/WASM-SIZE.md): the trial variants, as changes to a build and not to the compiler.

A variant is a dict: env (switches the compiler already reads, so the C text differs), cflags (added), drop (flags removed),
edits (names of EDITS, applied to a copy of the generated C), wasmopt (arguments of binaryen's wasm-opt after the link).
`parts` makes a variant from others, e.g. of('Oz', 'alloc-ool', 'wopt-Oz').
"""

import re

INLINE = 'static inline FMN_ALWAYS_INLINE '


def _noinline(*heads):
    def edit(text):
        for head in heads:
            old = INLINE + head
            assert old in text, old
            new = 'static FMN_NOINLINE ' + head
            text = text.replace(old, new)
        return text
    return edit


def _no_always_inline(text):
    old = '#  define FMN_ALWAYS_INLINE __attribute__((always_inline))'
    assert old in text
    return text.replace(old, '#  define FMN_ALWAYS_INLINE')


def _alloc_refill_ool(text):
    """the pool pop stays inline; an empty free list (the bump allocator, the header's writes, the counts) is one call"""
    head = INLINE + 'void *fmn_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {'
    assert head in text
    text = text.replace(head, 'static FMN_NOINLINE void *fmn_alloc_slow(size_t bytes, uint16_t tag, uint16_t nptr) {', 1)
    mark = '/* R2c-small 6:'
    assert mark in text
    fast = (head + '\n'
            '  size_t c = (bytes + 7) >> 3;\n'
            '  if (c < 2) c = 2;\n'
            '  if (c <= FMN_MAX_CLASS && fmn_free_list[c] != NULL) {\n'
            '    fmn_hdr *h = (fmn_hdr *)fmn_free_list[c];\n'
            '    fmn_free_list[c] = *(void **)h;\n'
            '    h->cls = (uint8_t)c; h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;\n'
            '    fmn_live_objects++; fmn_total_allocs++;\n'
            '    return h;\n'
            '  }\n'
            '  return fmn_alloc_slow(bytes, tag, nptr);\n'
            '}\n\n')
    return text.replace(mark, fast + mark, 1)


def _init_cold(text):
    """top level values are built once, in fmn_init: their cells come from the out of line allocator the runtime already has"""
    body = re.compile(r'^static [^\n;=]*\bval\d+_\w*\(void\) \{\n.*?^\}$', re.M | re.S)
    text, n = body.subn(lambda m: m.group(0).replace('fmn_alloc(', 'fmn_alloc_cold('), text)
    assert n > 0
    return text


EDITS = {
    'dup': _noinline('fmn_ref fmn_dup('),
    'drop': _noinline('void fmn_drop('),
    'free': _noinline('void fmn_free_obj('),
    'alloc': _noinline('void *fmn_alloc(size_t'),
    'reuse': _noinline('void *fmn_reuse('),
    'alloc-refill': _alloc_refill_ool,
    'init-cold': _init_cold,
    'no-always-inline': _no_always_inline,
}


WOPT_FEATURES = ['--enable-bulk-memory', '--enable-sign-ext', '--enable-mutable-globals', '--enable-nontrapping-float-to-int',
                 '--enable-multivalue', '--enable-reference-types']

NOINLINE_ENV = {'FIRMIANA_NO_INLINE': '1', 'FIRMIANA_NO_INLINE2': '1', 'FIRMIANA_NO_LIFTED_INLINE': '1'}

BASIC = {
    'base': {},
    'Oz': {'cflags': ['-Oz']},
    'Os': {'cflags': ['-Os']},
    'wopt-O3': {'wasmopt': ['-O3']},
    'wopt-Oz': {'wasmopt': ['-Oz']},
    # binaryen's memory packing splits the data at runs of zeros: fewer raw bytes, but the module compresses worse
    'no-packing': {'wasmopt': ['--skip-pass=memory-packing']},
    'flto': {'cflags': ['-flto']},
    'gc-sections': {'cflags': ['-ffunction-sections', '-fdata-sections', '-Wl,--gc-sections']},
    'jump-tables': {'drop': ['-fno-jump-tables']},
    'merge-functions': {'cflags': ['-Xclang', '-fmerge-functions']},
    'dup-ool': {'edits': ['dup']},
    'drop-ool': {'edits': ['drop']},
    'free-ool': {'edits': ['free']},
    'dupdrop-ool': {'edits': ['dup', 'drop']},
    'rc-ool': {'edits': ['dup', 'drop', 'free']},
    'alloc-ool': {'edits': ['alloc']},
    'alloc-refill-ool': {'edits': ['alloc-refill']},
    'rcalloc-ool': {'edits': ['dup', 'drop', 'free', 'alloc', 'reuse']},
    'no-always-inline': {'edits': ['no-always-inline']},
    'init-cold': {'edits': ['init-cold']},
    # switches of the compiler (code generation)
    'no-clo-steal': {'env': {'FIRMIANA_NO_CLO_STEAL': '1'}},
    'no-inline': {'env': NOINLINE_ENV},
    'no-inline1': {'env': {'FIRMIANA_NO_INLINE': '1'}},
    'no-lifted-inline': {'env': {'FIRMIANA_NO_LIFTED_INLINE': '1'}},
    'no-inline2': {'env': {'FIRMIANA_NO_INLINE2': '1'}},
    'no-known': {'env': {'FIRMIANA_NO_KNOWN': '1'}},
    'no-spec': {'env': {'FIRMIANA_NO_SPEC': '1'}},
}


def of(*parts):
    """the union of basic variants, named a+b+c"""
    out = {'env': {}, 'cflags': [], 'drop': [], 'edits': [], 'wasmopt': []}
    for p in parts:
        v = BASIC[p]
        out['env'].update(v.get('env', {}))
        for k in ('cflags', 'drop', 'edits', 'wasmopt'):
            out[k] += [x for x in v.get(k, []) if x not in out[k]]
    return out


def get(name):
    return of(*name.split('+'))
