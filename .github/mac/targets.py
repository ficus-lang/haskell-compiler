#!/usr/bin/env python3
"""targets.py FIRMIANA CC -- MAC-1: the 16 target programs on a host without the workspace. Each .fmn of
firmiana-tests/runall/suite.json is compiled by FIRMIANA to C, built by CC with the suite's flags and run; it must exit 0 and
the normalized output (as targets/run_all.py normalizes it) must have the sha256 of golden.sha256."""
import hashlib, json, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SUITE = os.path.join(HERE, "..", "..", "firmiana-tests", "runall")


def normalize(text, subs):
    lines = []
    for l in text.replace("\r", "").split("\n"):
        s = l.strip()
        if not s or s == "Running..." or s.startswith("("):
            continue
        for pat, rep in subs:
            l = re.sub(pat, rep, l)
        if l.endswith(": ()"):
            l = l[:-4]
        lines.append(l)
    return lines


def one(t, firmiana, cc, flags, want, work):
    src = os.path.abspath(os.path.join(SUITE, t["fmn"]))
    root = os.path.dirname(src)
    while not os.path.exists(os.path.join(root, "elm.json")):
        root = os.path.dirname(root)
    cfile, exe = os.path.join(work, t["name"] + ".c"), os.path.join(work, t["name"])
    steps = [("firmiana", [firmiana, "make", os.path.relpath(src, root), "--output=" + cfile], root),
             ("cc", [cc] + flags + t["c"].get("flags", []) + [cfile, "-o", exe, "-lm"], work),
             ("run", [exe], work)]
    for what, cmd, cwd in steps:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=600)
        if p.returncode != 0:
            return "%s failed (exit %d): %s" % (what, p.returncode, (p.stderr or p.stdout)[-1500:])
    got = "\n".join(normalize(p.stdout, t["c"].get("sub", [])))
    if hashlib.sha256(got.encode()).hexdigest() != want[t["name"]]:
        return "output differs:\n" + got[-1500:]
    return None


def main():
    firmiana, cc = os.path.abspath(sys.argv[1]), sys.argv[2]
    cfg = json.load(open(os.path.join(SUITE, "suite.json")))
    want = {n: h for h, n in (l.split() for l in open(os.path.join(HERE, "golden.sha256")))}
    bad = 0
    with tempfile.TemporaryDirectory() as work:
        for t in cfg["tests"]:
            why = one(t, firmiana, cc, cfg["c_flags"], want, work)
            bad += why is not None
            print("%-22s %s" % (t["name"], why or "ok"), flush=True)
    print("targets: %d programs, %d failed" % (len(cfg["tests"]), bad))
    sys.exit(1 if bad or len(cfg["tests"]) != 16 else 0)


if __name__ == "__main__":
    main()
