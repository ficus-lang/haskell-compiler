#!/usr/bin/env python3
"""split.py PREPROCESSED.i N OUTDIR: the `gcc -E` output of one generated C file as OUTDIR/sp.h (types, prototypes, inline
functions, extern declarations) and OUTDIR/part00.c .. (part00: every variable; the other functions in source order, N parts of
about equal bytes). `static` is removed from everything that is defined once."""
import os, re, sys
import clex

MARK = re.compile(r'^# \d+ "(.*?)"((?: \d)*)[ \t]*$')
INLINE = re.compile(r'\b(inline|__inline__|__inline)\b')
STATIC = re.compile(r'\bstatic\b[ \t]*')
ATTR = re.compile(r'__attribute__\s*\(\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)\)')
ANON = re.compile(r'\b(struct|union)(\s*)\{')


def name_of(proto):
    m = re.search(r'(\w+)\s*\(', ATTR.sub(" ", proto))
    return m.group(1) if m else None


def split_top(text, sep):
    """text cut at `sep` outside brackets and literals"""
    out, depth, at = [], 0, 0
    for m in re.finditer(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|[(){}\[\]]|' + re.escape(sep), text):
        t = m.group()
        if t in "([{": depth += 1
        elif t in ")]}": depth -= 1
        elif t == sep and depth == 0:
            out.append(text[at:m.start()]); at = m.end()
    out.append(text[at:])
    return out


def is_prototype(head):
    h = ATTR.sub(" ", head)
    if len(split_top(h, "=")) > 1: return False
    m = re.search(r'\(\s*(.)', h)
    return bool(m) and m.group(1) != "*"


def split(text, parts, out):
    os.makedirs(out, exist_ok=True)
    system, todo = False, []
    for s, e, body in clex.items(text):
        chunk = text[s:e]
        if body == -1:
            m = MARK.match(chunk.strip())
            if m: system = "3" in m.group(2).split()
            elif chunk.strip().startswith("#"): todo.append(("pragma", chunk.strip(), None))
            continue
        lines = chunk.split("\n")
        flag = system
        for line in lines:                                      # markers inside the item (between it and the one before)
            m = MARK.match(line)
            if m: system = "3" in m.group(2).split()
        plain = "\n".join(l for l in lines if not MARK.match(l)).strip()
        if not plain: continue
        first = next((l for l in lines if l.strip() and not l.startswith("#")), "")
        for line in lines:
            if line == first: break
            m = MARK.match(line)
            if m: flag = "3" in m.group(2).split()
        kind = "system" if flag else "ours"
        todo.append((kind, plain, None if body is None else plain.index("{", 0) if "{" in plain else None))
    inline = {name_of(p[:p.index("{")]) for k, p, b in todo if k == "ours" and b is not None and INLINE.search(p[:p.index("{")])}
    header, functions, data, tags, local_static = [], [], [], 0, 0
    for kind, plain, body in todo:
        if kind != "ours":
            header.append(plain); continue
        head = clex.code(plain)
        if head.startswith("typedef") or head.startswith("_Static_assert") or head.startswith("extern") or head.startswith("__extension__ typedef"):
            header.append(plain); continue
        if body is not None:
            brace = plain.index("{")
            sig = plain[:brace]
            if INLINE.search(sig):
                header.append(plain)
                local_static += len(re.findall(r'\bstatic\b(?![ \t]+const)', plain[brace:]))
                continue
            sig = STATIC.sub("", sig, count=1)
            header.append(clex.code(sig) + ";")
            functions.append(sig + plain[brace:])
            continue
        if is_prototype(head):
            header.append(plain if INLINE.search(head) or name_of(head) in inline else STATIC.sub("", plain, count=1))
            continue
        decl = head[:-1] if head.endswith(";") else head
        if re.match(r'^(static\s+)?(struct|union|enum)\b[^={]*(\{.*\})?\s*$', decl, re.S) and len(split_top(decl, "=")) == 1 and (decl.rstrip().endswith("}") or len(decl.split()) <= 3):
            header.append(plain); continue
        decl = STATIC.sub("", decl, count=1)
        m = ANON.search(decl)
        if m and m.start() < len(split_top(decl, "=")[0]):       # an anonymous struct type gets a tag, declared once
            tags += 1
            open_at, depth, k = m.end() - 1, 0, m.end() - 1
            while True:
                depth += {"{": 1, "}": -1}.get(decl[k], 0)
                if depth == 0: break
                k += 1
            tag = "%s fic_split_tag%d" % (m.group(1), tags)
            header.append(tag + " " + decl[open_at:k + 1] + ";")
            decl = decl[:m.start()] + tag + decl[k + 1:]
        declarators = split_top(decl, ",")
        declared = [split_top(d, "=")[0].rstrip() for d in declarators]
        header.append("extern " + ", ".join(declared) + ";")
        data.append(decl + ";")
    with open(os.path.join(out, "sp.h"), "w") as f:
        f.write("\n".join(header) + "\n")
    total = sum(len(x) for x in functions)
    groups, done = [[] for _ in range(parts)], 0
    for fn in functions:
        groups[min(parts - 1, done * parts // max(total, 1))].append(fn)
        done += len(fn)
    files = []
    for i, g in enumerate(groups):
        path = os.path.join(out, "part%02d.c" % i)
        with open(path, "w") as f:
            f.write('#include "sp.h"\n' + "\n".join((data if i == 0 else []) + g) + "\n")
        files.append(path)
    return {"header_bytes": os.path.getsize(os.path.join(out, "sp.h")), "functions": len(functions), "variables": len(data),
            "tags": tags, "local_static_in_inline": local_static}


if __name__ == "__main__":
    print(split(open(sys.argv[1], errors="surrogateescape").read(), int(sys.argv[2]), sys.argv[3]))
