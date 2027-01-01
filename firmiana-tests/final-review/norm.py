#!/usr/bin/env python3
"""Output of Elm 0.19.3 with vecshim -> as Firmiana prints it: `Vector (Array.fromList [..])` is `Vector.fromList [..]` (nested too)."""
import sys


def norm(s):
    k, out, i, close = "Vector (Array.fromList ", [], 0, []
    depth, instr = 0, False
    while i < len(s):
        c = s[i]
        if instr:
            out.append(s[i:i + 2] if c == "\\" else c); i += 2 if c == "\\" else 1; instr = c != '"'; continue
        if s.startswith(k, i):
            out.append("Vector.fromList "); i += len(k); close.append(depth); depth += 1; continue
        if c == '"': instr = True
        elif c == "(": depth += 1
        elif c == ")":
            depth -= 1
            if close and close[-1] == depth: close.pop(); i += 1; continue
        out.append(c); i += 1
    return "".join(out)


if __name__ == "__main__": sys.stdout.write(norm(sys.stdin.read()))
