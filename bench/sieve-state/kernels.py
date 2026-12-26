#!/usr/bin/env python3
"""SIEVE-STATE step 3 (docs/notes/SIEVE-STATE.md): put the C kernels in place of the cull loop.

usage: kernels.py COUNTSPLIT.c OUT.c

In the C that `fmn make` generated from bench/gourdon (CountSplit.fmn), the body of the one
function f<N>_cullKept (Sieve.Kept.cullKept) is replaced by a call of the kernels of
bench/sieve-state/ceiling.c: one pass, 8 culls per wheel turn, byte writes, literal masks, entered at
the entry's wheel position. Nothing else changes: the kept state, the pages, the pattern and the
count stay Firmiana. For measuring only; compare the answers with the unedited program's.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def kernels():
    text = open(os.path.join(HERE, "ceiling.c")).read()
    start = text.index("/* ---- the 64 kernels ---- */")
    end = text.index("KERNEL(0) KERNEL(1)")
    end = text.index("\n", end) + 1
    return text[start:end]


BODY = """{
  /* SIEVE-STATE step 3: the C kernels stand in for the generated cull */
  v_words = fmn_vector_own(v_words, "Sieve.Kept.cullKept");
  uint8_t *s = (uint8_t *)&FMN_VECTOR_AT(v_words, uint64_t, 0);
  int64_t i = (v_entry >> 3) - v_startByte, q = v_prime / 30;
  uint8_t j = (uint8_t)(v_entry & 7);
  switch (v_prime % 30) {
    case 1: cull_0(s, v_pageBytes, v_prime, q, &i, &j); break;
    case 7: cull_1(s, v_pageBytes, v_prime, q, &i, &j); break;
    case 11: cull_2(s, v_pageBytes, v_prime, q, &i, &j); break;
    case 13: cull_3(s, v_pageBytes, v_prime, q, &i, &j); break;
    case 17: cull_4(s, v_pageBytes, v_prime, q, &i, &j); break;
    case 19: cull_5(s, v_pageBytes, v_prime, q, &i, &j); break;
    case 23: cull_6(s, v_pageBytes, v_prime, q, &i, &j); break;
    default: cull_7(s, v_pageBytes, v_prime, q, &i, &j); break;
  }
  return (fmn_s_pi){ v_words, 8 * (v_startByte + v_pageBytes + i) + j };
}
"""


def main():
    source, target = sys.argv[1], sys.argv[2]
    text = open(source).read()
    found = list(re.finditer(r"^static fmn_s_pi f\d+_cullKept\(int64_t v_prime, int64_t v_entry, "
                             r"int64_t v_startByte, int64_t v_pageBytes, fmn_ref v_words\) \{\n.*?^\}\n",
                             text, re.M | re.S))
    if len(found) != 1:
        sys.exit("FAIL: %d definitions of cullKept, not 1" % len(found))
    m = found[0]
    header = m.group(0)[:m.group(0).index("{")]
    text = text[:m.start()] + kernels() + "\n" + header + BODY + text[m.end():]
    open(target, "w").write(text)
    print("cullKept replaced by the kernels")


main()
