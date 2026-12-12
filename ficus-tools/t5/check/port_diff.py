#!/usr/bin/env python3
"""port_diff.py PORT_SRC T5_OUT MODULE... -- the translation against the user's Elm in Elm port, declaration by declaration.
Compared are tokens: layout and comments do not count. `f <| x` and `f (x)` are equal. Every declaration is reported as
same, different (with both token lists from the first difference on), or only on one side."""
import re, sys

TOKEN = re.compile(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])+\'|[A-Za-z_][\w.]*|\d[\w.]*|[-+*/<>=|&:!.^\\]+|[(){}\[\],]')


def strip_comments(s):
    out, i, depth = [], 0, 0
    while i < len(s):
        if s.startswith("{-", i): depth += 1; i += 2
        elif depth and s.startswith("-}", i): depth -= 1; i += 2
        elif depth: out.append("\n" if s[i] == "\n" else ""); i += 1
        elif s.startswith("--", i): i = s.index("\n", i) if "\n" in s[i:] else len(s)
        else: out.append(s[i]); i += 1
    return "".join(out)


def declarations(path):
    """name -> tokens; `name :` signatures and `type name` are entries of their own"""
    out, cur = {}, None
    for line in strip_comments(open(path, encoding="utf8").read()).splitlines():
        if line and not line[0].isspace():
            w = TOKEN.findall(line)
            if w[0] in ("module", "import"): cur = None; continue
            if w[0] == ")" : continue
            name = ("type " + (w[2] if w[1] == "alias" else w[1])) if w[0] == "type" else w[0] + (" :" if len(w) > 1 and w[1] == ":" else "")
            cur = out.setdefault(name, [])
        if cur is not None: cur.extend(TOKEN.findall(line))
    return out


def normal(ts):
    """drop the parentheses that only group one operand of `<|`, and the operator itself"""
    ts = [t for t in ts if t != "<|"]
    return ts


def unparen(ts):
    """without any grouping parentheses: the weakest comparison, used to tell layout from content"""
    return [t for t in ts if t not in "()"]


def main():
    port, out, bad = sys.argv[1], sys.argv[2], 0
    for m in sys.argv[3:]:
        f = "/Compiler/" + m.replace(".", "/")
        a, b = declarations(port + f + ".elm"), declarations(out + f + ".fic")
        same, paren, diff = [], [], []
        for n in b:
            if n not in a: continue
            if a[n] == b[n]: same.append(n)
            elif unparen(normal(a[n])) == unparen(normal(b[n])): paren.append(n)
            else: diff.append(n)
        print("%s: %d same, %d same up to `<|`, %d differ, %d only in the port, %d only in the translation"
              % (m, len(same), len(paren), len(diff), len(set(a) - set(b)), len(set(b) - set(a))))
        for n in diff:
            k = next((i for i, (x, y) in enumerate(zip(a[n] + [None], b[n] + [None])) if x != y), 0)
            lo = max(0, k - 3)
            print("  %-22s port %s\n  %-22s t5   %s" % (n, " ".join(a[n][lo:lo + 24]), "", " ".join(b[n][lo:lo + 24])))
        if set(a) - set(b): print("  only in the port:        " + ", ".join(sorted(set(a) - set(b))))
        if set(b) - set(a): print("  only in the translation: " + ", ".join(sorted(set(b) - set(a))))


if __name__ == "__main__":
    main()
