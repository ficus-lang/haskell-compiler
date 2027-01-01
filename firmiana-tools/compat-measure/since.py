"""since.py -- the run against December's (results/compat-measure): the table of sorted counts side by side, and every program
whose result became worse or became the same. December's table is read from its summary.md; the programs from its
results.jsonl with its reruns."""

import glob, json, os, re

BAD, GOOD, NOT = "bad", "good", "not compared"


def lines(path):
    return [json.loads(l) for l in open(path) if l.strip()]


def results(folder):
    res = {r["id"]: r for r in lines(os.path.join(folder, "results.jsonl"))}
    for p in sorted(glob.glob(os.path.join(folder, "rerun-*.jsonl"))):
        res.update((r["id"], r) for r in lines(p))
    return res


def state(r, target):
    v = r.get(target)
    if target == "js":
        return GOOD if v == "identical" or (v == "listed" and r.get("jstrace") != "differs") else BAD
    if v in ("same", "built (gui, not run)"): return GOOD
    if v == "n/a" or str(v).startswith("built, "): return NOT
    return BAD


def counts(path):
    """{row name: [JavaScript, WebAssembly page, native]} of the "Sorted counts" table of a summary.md"""
    text = open(path).read().split("## Sorted counts, per target")[1].split("\n## ")[0]
    rows = {}
    for m in re.finditer(r"^\| (.+?) \| (\d+) \| (\d+) \| (\d+) \|$", text, re.M):
        rows[m.group(1).replace("Ficus", "Firmiana")] = [int(x) for x in m.group(2, 3, 4)]
    return rows


def compare(old_dir, now, targets):
    """(worse, better): {target: [program]} among the programs Elm builds now"""
    old = results(old_dir)
    worse, better = ({t: [] for t, _ in targets} for _ in range(2))
    for r in now:
        o = old.get(r["id"])
        if not o or o.get("elm") != "ok": continue
        for t, _ in targets:
            was, is_ = state(o, t), state(r, t)
            if is_ == BAD and was != BAD: worse[t].append(r["id"])
            if is_ == GOOD and was != GOOD: better[t].append((r["id"], was))
    return worse, better
