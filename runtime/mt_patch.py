#!/usr/bin/env python3
"""T1c-m: apply the sections of runtime/fic_mt.h to a runtime file (the rule of Ficus.Mono.MtPatch, for the runtime tests).

  python3 runtime/mt_patch.py FILE.h > OUT.h        # FILE is fic_rt.h or fic_vector.h (matched by its base name)

Every block named by a section of fic_mt.h is wrapped as `#ifndef FIC_MT / block / #else / section / #endif`. Exit 1 when a block's
first line does not occur exactly once or its last line differs."""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))


def sections(mt_text):
    lines, out, i = mt_text.split("\n"), [], 0
    while i < len(lines):
        if lines[i].startswith("/*@mt "):
            _, fname, count = lines[i][2:].split(" ")
            first, last = lines[i + 1], lines[i + 2]
            if lines[i + 3] != "*/": raise SystemExit("fic_mt.h: bad section head at line %d" % (i + 1))
            j = i + 4
            while lines[j] != "/*@end*/": j += 1
            out.append((fname, int(count), first, last, lines[i + 4:j]))
            i = j
        i += 1
    return out


def patch(fname, text, mt_text):
    lines = text.split("\n")
    for f, count, first, last, body in sections(mt_text):
        if f != fname: continue
        at = [k for k, l in enumerate(lines) if l == first]
        if len(at) != 1: raise SystemExit("mt_patch: %s: `%s` occurs %d times" % (fname, first, len(at)))
        k = at[0]
        if lines[k + count - 1] != last: raise SystemExit("mt_patch: %s: block at `%s` does not end with `%s`" % (fname, first, last))
        lines[k:k + count] = ["#ifndef FIC_MT"] + lines[k:k + count] + ["#else"] + body + ["#endif"]
    return "\n".join(lines)


if __name__ == "__main__":
    src = sys.argv[1]
    sys.stdout.write(patch(os.path.basename(src), open(src).read(), open(os.path.join(HERE, "fic_mt.h")).read()))
