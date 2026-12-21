#!/usr/bin/env python3
"""A stand-in for compiler work that does not exist yet (docs/notes/PRIME-ALG.md).

usage: standin.py IN.c OUT.c NAME...

Edits the generated C of the functions called f<N>_NAME: every vector range test in them becomes
true, as if the compiler had proved it or hoisted it out of the loop. The result is for measuring
only: compare its answers with those of the unedited program. Fails when a name is not found.
"""
import re
import sys

READ = re.compile(
    r"if \(INT64_C\(0\) <= (\w+)\) \{\n\s*int64_t (\w+) = FIC_VECTOR_LEN\(\w+\);\n"
    r"\s*(\w+) = \(\1 < \2\);\n\s*\} else \{\n\s*\3 = 0;\n\s*\}")


def main():
    source, target, names = sys.argv[1], sys.argv[2], sys.argv[3:]
    text = open(source).read()
    text = text.replace("#define FIC_VECTOR_IN_RANGE(",
                        "#define FIC_IN_RANGE_STANDIN(v, i) ((void)(v), (void)(i), 1)\n"
                        "#define FIC_VECTOR_IN_RANGE(", 1)
    for name in names:
        found = list(re.finditer(r"^static [\w ]+ f\d+_%s\([^;{]*\{\n.*?^\}" % re.escape(name),
                                 text, re.M | re.S))
        if not found:
            sys.exit("FAIL: no function " + name)
        count = 0
        for m in reversed(found):
            body, reads = READ.subn(r"\3 = 1;", m.group(0))
            writes = body.count("FIC_VECTOR_IN_RANGE(")
            body = body.replace("FIC_VECTOR_IN_RANGE(", "FIC_IN_RANGE_STANDIN(")
            text = text[:m.start()] + body + text[m.end():]
            count += reads + writes
        print("%-16s %d functions, %d range tests" % (name, len(found), count))
    open(target, "w").write(text)


main()
