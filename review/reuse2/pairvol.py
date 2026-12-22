import re, sys
# variant of a C text with volatile pattern loads: keep `volatile` only on a load whose cell has a neighbouring field (index +-1)
# loaded as a volatile too in the same run of declarations (the pair that SLP would join); mode "refs": keep only fic_ref loads
src, dst, mode = sys.argv[1:4]
lines = open(src).read().split("\n")
pat = re.compile(r"^(\s*)(\w+) (v_\w+) = \(\*\((\w+) volatile \*\)&(.*)->(\w)(\d+)\);$")
plain = lambda m: "%s%s %s = %s->%s%s;" % (m.group(1), m.group(2), m.group(3), m.group(5), m.group(6), m.group(7))
i = 0; kept = dropped = 0
while i < len(lines):
    if not pat.match(lines[i]): i += 1; continue
    j = i; group = []
    while j < len(lines) and (pat.match(lines[j]) or re.match(r"^\s*\(void\)v_\w+;$", lines[j]) or re.match(r"^\s*\w+ v_\w+ = [^;]*;$", lines[j])):
        m = pat.match(lines[j])
        if m: group.append((j, m))
        j += 1
    cells = {}
    for (j2, m) in group: cells.setdefault(m.group(5), []).append(m)
    for (j2, m) in group:
        if mode == "pair":
            # field order in an object: r0.. then scalars; neighbours = consecutive index of the same letter, or the last r and first scalar
            mine = (m.group(6), int(m.group(7)))
            others = [(o.group(6), int(o.group(7))) for o in cells[m.group(5)] if o is not m]
            keep = any(o[0] == mine[0] and abs(o[1] - mine[1]) == 1 for o in others) or any(o[0] != mine[0] for o in others)
        else:
            keep = m.group(2) == "fic_ref"
        if keep: kept += 1
        else: lines[j2] = plain(m); dropped += 1
    i = j
open(dst, "w").write("\n".join(lines))
print("%s: kept %d volatile loads, made %d plain" % (dst.split("/")[-1], kept, dropped))
