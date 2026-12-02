#!/usr/bin/env python3
"""CASE-sw part A: the hand form of the benchmark. Rewrites the if/else chain of the `update` function in the generated C
into `switch (tag)`: the tag is read once, the branches of one constructor keep their order as an if chain inside its
case (with their sub-pattern tests), and the wildcard branch runs after the switch (every branch body of the benchmark
ends in `return`, which this script checks, so `break` leads only to the wildcard code).

usage: toswitch.py IN.c OUT.c [FUNCTION_SUFFIX]   (default suffix _update)
"""
import re, sys

TAG = re.compile(r"^\(\(fic_hdr \*\)\((s\d+)\)\)->tag == (\d+)u$")

def split_and(cond):
    parts, depth, cur, i = [], 0, "", 0
    while i < len(cond):
        if cond.startswith(" && ", i) and depth == 0:
            parts.append(cur); cur = ""; i += 4; continue
        ch = cond[i]; depth += (ch == "(") - (ch == ")"); cur += ch; i += 1
    parts.append(cur)
    return parts

def parse_chain(lines, i, ind):
    """lines[i] is `<ind>if (C) {`: returns ([(cond, body_lines)], tail_lines, next_index)"""
    branches = []
    while True:
        line = lines[i]
        assert line.startswith(ind + "if (") and line.endswith(") {"), line
        cond = line[len(ind) + 4:-3]
        j = i + 1; body = []
        while lines[j] != ind + "} else {":
            body.append(lines[j]); j += 1
        branches.append((cond, body))
        nxt = lines[j + 1]; inner = ind + "  "
        if nxt.startswith(inner + "if ("):
            sub, tail, k = parse_chain(lines, j + 1, inner)
            assert lines[k] == ind + "}", lines[k]
            return branches + sub, tail, k + 1
        tail = []; k = j + 1
        while lines[k] != ind + "}":
            tail.append(lines[k]); k += 1
        return branches, tail, k + 1

def dedent(body, n):
    return [l[n:] if l.startswith(" " * n) else l for l in body]

def rewrite(lines, start, ind):
    branches, tail, end = parse_chain(lines, start, ind)
    scrut = None; groups = []; default = None
    for cond, body in branches:
        if cond == "1":
            default = body; break
        cs = split_and(cond)
        m = TAG.match(cs[0]); assert m, cond
        scrut = scrut or m.group(1); assert m.group(1) == scrut
        rest = cs[1:]
        if not any(b.lstrip().startswith("return ") for b in body[-1:]):
            raise SystemExit("toswitch: a branch body does not end in return")
        tag = int(m.group(2))
        if groups and groups[-1][0] == tag: groups[-1][1].append((rest, body))
        else:
            assert all(g[0] != tag for g in groups), "constructor branches not adjacent"
            groups.append((tag, [(rest, body)]))
    out = [ind + "switch (((fic_hdr *)(%s))->tag) {" % scrut]
    for tag, bs in groups:
        out.append(ind + "  case %du: {" % tag)
        for n, (rest, body) in enumerate(bs):
            kw = "if" if n == 0 else "} else if"
            if rest:
                out.append(ind + "    %s (%s) {" % (kw, " && ".join(rest)))
                out += reindent(body, len(ind) + 6)
            else:
                out.append(ind + ("    } else {" if n > 0 else "    {"))
                out += reindent(body, len(ind) + 6)
                out.append(ind + "    }"); break
        else:
            out.append(ind + "    }")
        out.append(ind + "    break;")
        out.append(ind + "  }")
    out.append(ind + "  default: break;")
    out.append(ind + "}")
    out += reindent(default if default is not None else tail, len(ind))
    return lines[:start] + out + lines[end:]

def reindent(body, n):
    if not body: return []
    m = min(len(l) - len(l.lstrip()) for l in body if l.strip())
    return [" " * n + l[m:] for l in body]

def main():
    src, dst = sys.argv[1], sys.argv[2]
    suffix = sys.argv[3] if len(sys.argv) > 3 else "_update"
    lines = open(src).read().split("\n")
    fn = [k for k, l in enumerate(lines) if re.match(r"^static int64_t f\d+%s\(fic_ref v_msg, .*\) \{$" % suffix, l)]
    assert len(fn) == 1, fn
    k = fn[0]
    while not lines[k].startswith("  if ("): k += 1
    lines = rewrite(lines, k, "  ")
    open(dst, "w").write("\n".join(lines))

if __name__ == "__main__":
    main()
