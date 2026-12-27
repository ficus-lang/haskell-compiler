#!/usr/bin/env python3
"""VEC-REC hand edits (docs/notes/VEC-REC.md): hand.py PROG VARIANT IN.c OUT.c

PROG: nbody riv units lisp inner. VARIANT, letters of: a = get then field loads only the fields used, b = set of an updated record stores
only the changed fields (r with b: the whole record is stored, only the counts of unchanged references go), c = the record parameter of the loop in locals, w (alone) = every read of a
whole record copies it field by field, no analysis, k = the
slow path of an update takes the address of a copy (CGen.ColdStore for records), t = the TAKE rule for `Vector.set` (alone):
the references are moved out of a unique vector before the update, as `Vector.update` does, p (with a, c) = and passed as one argument
for each field, v (with a) = those loads are volatile (one 8 byte load each). Works on the C of bin/elmficINTEG37e; every edit asserts that
it found its place. The unique, in range path only: the slow path (`fmn_vector_set`) still gets the whole record.
"""
import re
import sys

prog, variant, src, dst = sys.argv[1:]
text = open(src).read()
STRUCT = {"nbody": "fmn_s_ddddddd", "riv": "fmn_s_ddddddd", "units": "fmn_s_ddiddpi", "lisp": "fmn_s_pp", "inner": "fmn_s_ip"}[prog]
decl = re.search(r"typedef struct \{ (.*?) \} " + STRUCT + ";", text)[1]
FIELDS = [d.split() for d in decl.split(";") if d.strip()]           # [type, name]
count = {"a": 0, "b": 0, "c": 0, "t": 0, "w": 0, "k": 0}


def aliases(body, root):
    names, more = {root}, True
    while more:
        more = False
        for m in re.finditer(STRUCT + r" (\w+) = (\w+);", body):
            if m[2] in names and m[1] not in names and not m[1].startswith(("tail", "vx")):
                names.add(m[1])
                more = True
    return names


def edit(body):
    got = re.search(r"^( +)" + STRUCT + r" (vg\d+) = FMN_VECTOR_GET\((\w+), " + STRUCT + r", ([^;]+)\);\n", body, re.M)
    if not got:
        return body
    ind, vg, vec, idx = got.groups()
    if "t" in variant and re.search(r"fmn_ref (upd\d+) = " + vec + r";\n +if \(\1->rc == 1 && FMN_VECTOR_IN_RANGE\(\1, " + re.escape(idx) + r"\)", body):
        for f in [f[1] for f in FIELDS if f[0] == "fmn_ref"]:
            dup = "fmn_dup(%s.%s);" % (vg, f)
            assert body.count(dup) == 1
            body = body.replace(dup, "if (%s->rc == 1) { FMN_VECTOR_AT(%s, %s, %s).%s = fmn_nil(); } else { %s }" % (vec, vec, STRUCT, idx, f, dup))
        count["t"] += 1
    if "w" in variant:
        body = re.sub(r"^( +)" + STRUCT + r" (vg\d+) = (FMN_VECTOR_GET\(\w+, " + STRUCT + r", [^;]+\));\n", lambda m: "%s%s *q_%s = &%s; %s %s = { %s };\n" % (
            m[1], STRUCT, m[2], m[3], STRUCT, m[2], ", ".join("q_%s->%s" % (m[2], f[1]) for f in FIELDS)), body, flags=re.M)
        count["w"] += 1
        return body
    names = aliases(body, vg)
    field_of = {}                                                    # a C variable that holds field k of the element
    for m in re.finditer(r" (\w+) = \(?(\w+)\)?\.(f\d+);", body):
        if m[2] in names:
            field_of[m[1]] = m[3]
    # (b) the store of { v | f = e } at the index and vector it was read from
    if "b" in variant:
        for m in list(re.finditer(STRUCT + r" (a\d+) = \(" + STRUCT + r"\)\{ ([^}]*) \};\n +" + STRUCT + r" (vx\d+) = \1;\n +fmn_ref (upd\d+) = (\w+);\n", body)):
            changed = [f[1] for f, e in zip(FIELDS, m[2].split(", ")) if field_of.get(e) != f[1]]
            if m[5] != vec or len(changed) == len(FIELDS):
                continue
            at = "FMN_VECTOR_AT(%s, %s, %s)" % (m[4], STRUCT, idx)
            store = at + " = " + m[3] + ";"
            assert body.count(store) == 1
            if "r" not in variant:
                body = body.replace(store, "{ %s *p_ = &%s; %s }" % (STRUCT, at, " ".join("p_->%s = %s.%s;" % (f, m[3], f) for f in changed)))
            refs = [f[1] for f in FIELDS if f[0] == "fmn_ref"]
            for r in refs:                                           # an unchanged reference: no count for the copy, none for the old one
                assert r not in changed
                old = " fmn_drop(old_%s.%s);" % (m[4], r)
                assert old in body
                body = body.replace(old, "").replace("%s old_%s = %s; " % (STRUCT, m[4], at), "")
                dup = "fmn_dup(%s.%s);\n" % (vg, r)
                assert dup in body
                body = body.replace(dup, "", 1)
                slow = re.search(r"( +)else " + m[4] + r" = (fmn_vector_set\(.*\));", body)
                body = body.replace(slow[0], "%selse { fmn_dup(%s.%s); %s = %s; }" % (slow[1], m[3], r, m[4], slow[2]))
            count["b"] += 1
    # (a) one load for each field that is used, no copy of the record
    if "a" in variant:
        line = got[0]
        whole = False
        for n in names:
            for m in re.finditer(r"\b" + n + r"\b(?!\)?\.f\d)", body):
                rest = body[body.rfind("\n", 0, m.start()) + 1:body.find("\n", m.start())]
                if re.match(r" +" + STRUCT + r" \w+ = \w+;$", rest) and not re.match(r" +" + STRUCT + r" (tail|vx)", rest):
                    continue
                if rest.strip().startswith("(void)") or rest + "\n" == line:
                    continue
                whole = True
        used = [f for f in FIELDS if whole or any(re.search(r"\b" + n + r"\)?\." + f[1] + r"\b", body) for n in names)]
        for r in [f for f in FIELDS if f[0] == "fmn_ref"]:           # a count that is only taken and given back
            d, k = "fmn_dup(%s.%s);" % (vg, r[1]), None
            drops = [n for n in names if "fmn_drop(%s.%s);" % (n, r[1]) in body]
            reads = [n for n in names if re.search(r"= \(?" + n + r"\)?\." + r[1] + ";", body)]
            if d in body and drops and not reads and not whole:
                body = body.replace(d + "\n", "\n").replace("fmn_drop(%s.%s);" % (drops[0], r[1]), "")
                used = [f for f in used if f != r]
        new = "%s%s *q_%s = &FMN_VECTOR_GET(%s, %s, %s);\n" % (ind, STRUCT, vg, vec, STRUCT, idx)
        load = "*(%s volatile *)&q_%s->%s" if "v" in variant else "%.0sq_%s->%s"
        new += "".join("%s%s %s_%s = %s;\n" % (ind, f[0], vg, f[1], load % (f[0], vg, f[1])) for f in used)
        body = body.replace(line, new)
        for n in names:                                              # first the aliases, then their uses
            body = re.sub(r"^ +" + STRUCT + " " + n + r" = \w+;\n", "", body, flags=re.M)
        for n in names:
            body = re.sub(r"^ +\(void\)" + n + r";\n", "", body, flags=re.M)
            body = re.sub(r"\(" + n + r"\)\.(f\d)", vg + r"_\1", body)
            body = re.sub(r"\b" + n + r"\.(f\d)", vg + r"_\1", body)
            if whole:
                body = re.sub(r"\b" + n + r"\b", "(%s){ %s }" % (STRUCT, ", ".join(vg + "_" + f[1] for f in FIELDS)), body)
        count["a"] += 1
    return body


PARAMS = ", ".join("%s v_a_%s" % tuple(f) for f in FIELDS)


def locals_of_parameter(body):
    """(c) `against`: the record parameter lives in one local for each field; stored whole only at the end"""
    p = "v_a"
    if not re.search(r"_against\([^)]*" + STRUCT + " " + p, body):
        return body
    lit = re.search(r"^ +" + STRUCT + r" (tail\d+) = \(" + STRUCT + r"\)\{ ([^}]*) \};\n", body, re.M)
    vals = lit[2].split(", ")
    body = body.replace(lit[0], "")
    body = re.sub(r"^( +)" + p + " = " + lit[1] + ";\n", lambda m: m[1] + " ".join(
        "%s_%s = %s;" % (p, f[1], e) for f, e in zip(FIELDS, vals)) + "\n", body, flags=re.M)
    up = re.search(r"^ +" + STRUCT + r" (\w+) = " + p + ";\n(?= +double)", body, re.M)
    body = body.replace(up[0], "")
    for n in (p, up[1]):
        body = body.replace("(%s).f" % n, "%s_f" % p)
    body = re.sub(r"(vx\d+) = " + p + ";", r"\1 = (%s){ %s };" % (STRUCT, ", ".join(p + "_" + f[1] for f in FIELDS)), body)
    # what the fields of the updated record were loaded into keeps the unchanged ones out of the loop
    head = "".join("  %s %s_%s = %s.%s;\n" % (f[0], p, f[1], p, f[1]) for f in FIELDS)
    body = body.replace("  for (;;) {\n", head + "  for (;;) {\n", 1)
    if "p" in variant:
        body = body.replace(head, "", 1).replace(STRUCT + " " + p, PARAMS, 1)
        body = body.replace("(void)%s;\n" % p, "")
    count["c"] += 1
    return body


def cold(body):
    """(k) the slow path takes the address of a copy, so the new record need not live in memory"""
    def one(m):
        if STRUCT + " " + m[3] + " =" not in body:
            return m[0]
        count["k"] += 1
        return "{ %s cold_ = %s; %s = %s&cold_%s }" % (STRUCT, m[3], m[1], m[2], m[4])
    return re.sub(r"\b(upd\d+) = (fmn_vector_(?:set|push)\([^;]*?)&(vx\d+)([^;]*;)", one, body)


out = []
only = None if prog != "lisp" else ("indexFrom_unbox", "findFrom_unbox", "bindFrom")
for part in re.split(r"(?<=\n\}\n)", text):
    head = re.search(r"^static [^\n]*? f\d+_(\w+)\([^\n]*\) \{$", part, re.M)
    if head and STRUCT in part and (only is None or head[1] in only) and "_vector" not in head[1]:
        part = edit(part) if variant != "k" else part
        if "k" in variant:
            part = cold(part)
        if "c" in variant:
            part = locals_of_parameter(part)
    out.append(part)
text = "".join(out)
if "p" in variant:
    text = re.sub(r"(_against\([^)]*)" + STRUCT + r" v_a(, [^)]*\);)", lambda m: m[1] + PARAMS + m[2], text)
    text, n = re.subn(r"(= f\d+_against\([^)]*?)\(" + STRUCT + r"\)\{ ([^}]*) \}", r"\1\2", text)
    assert n == 1
for letter in variant:
    assert count.get(letter, 1) > 0, letter
open(dst, "w").write(text)
print(prog, variant, count)
