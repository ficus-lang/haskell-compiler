#!/usr/bin/env python3
"""ITER-e (docs/ITER-DESIGN.md sections 1 and 3, the List rewrite table; Firmiana.Mono.ListFuse): List chains with calm functions are one
loop; with a Debug.log, a crash or an unknown function in a function they stay Elm's code.

Programs src/*.elm (plain Elm); expected outputs from Elm 0.19.3 (--golden): stdout and, for a program that crashes, one line
`CRASH: <key>` (the user message of a Debug.todo, else the first line of the error) that the C build's stderr must give too.
Legs of every program: --rc with gcc and clang -O2 -Wall -Wextra -pedantic, gcc with ASan/UBSan and -DFMN_STATS (0 live objects, not
for the crashes), gcc -DFMN_DROP_ALL (0 bad, 0 live), --rc with FIRMIANA_NO_LISTFUSE=1; every compile with FIRMIANA_KNOWN_CHECK=1 (RcCheck
runs in every --rc compile). The number of chains rewritten (FIRMIANA_LISTFUSE_STATS) equals COUNTS; in the Fuse programs no loop calls
a closure (`fmn_ap`); FuseRange's allocation count is the same at size 1000 and 2000 (no list).

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--golden] [--only a,b]
"""
import argparse, os, re, shutil, subprocess, sys, tempfile
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, RT, SAN, WARN, WS, Run, node, project      # noqa: E402

COUNTS = {"FuseList": 19, "FuseRange": 5, "NoFuse": 0, "CrashTodo": 1, "CrashEq": 1}
CRASHES = ["CrashTodo", "CrashEq"]
SIZE = "\nsize =\n    1000\n"
NOISE = ("FMN_STATS", "FMN_DROP_ALL", "Compiled in DEV mode")


def crash_key_js(err):
    """the message of the uncaught Error node prints (between `Error: ` and the stack)"""
    ls = err.splitlines()
    i = next((k for k, l in enumerate(ls) if l.startswith("Error: ")), None)
    if i is None: return "?"
    rest = ls[i + 1:]
    body = [ls[i][len("Error: "):]] + rest[: next((k for k, l in enumerate(rest) if l.startswith("    at ")), len(rest))]
    if body[0].startswith("TODO in module"):
        return "TODO: " + "\n".join(body[2:]).strip()
    return body[0]


def crash_key_c(err):
    ls = [l for l in err.splitlines() if not l.startswith(NOISE)]
    if not ls: return "?"
    if ls[0] == "TODO": return "TODO: " + "\n".join(ls[2:]).strip()
    return ls[0]


def golden(a, t, env, tmp, name):
    d = os.path.join(tmp, "golden-" + name)
    project(d, [os.path.join(HERE, "src", name + ".elm")])
    p = subprocess.run([a.ref, "make", "src/%s.elm" % name, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: elm: %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    r = node(d, "x.js", name, env)
    out = "".join(l for l in r.stdout.splitlines(True) if not l.startswith(NOISE))
    if name in CRASHES:
        if r.returncode == 0: t.fail("golden %s: Elm did not crash" % name); return
        out += "CRASH: %s\n" % crash_key_js(r.stderr)
    elif r.returncode: t.fail("golden %s: node: %s" % (name, r.stderr[-600:])); return
    open(os.path.join(getattr(a, "golden_dir", None) or os.path.join(HERE, "expected"), name + ".out"), "w").write(out)
    t.good("golden %s written" % name)


def compile_c(a, d, name, env, out, extra_env=None):
    e = dict(env, FIRMIANA_KNOWN_CHECK="1", FIRMIANA_LISTFUSE_STATS="1", **(extra_env or {}))
    p = subprocess.run([a.elm, "make", "src/%s.elm" % name, "--output=" + out, "--rc"], cwd=d, env=e, capture_output=True, text=True)
    m = re.search(r"FIRMIANA_LISTFUSE_STATS: (\d+)", p.stdout + p.stderr)
    return p, int(m.group(1)) if m else None


def build_run(t, d, c, cc, flags, env, tag):
    exe = os.path.join(d, tag.replace(" ", "_"))
    b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
    if b.returncode or b.stderr: t.fail("%s: %s" % (tag, b.stderr[-600:])); return None
    return subprocess.run(CAP + [exe], capture_output=True, text=True, env=env, cwd=d)


def allocs(r):
    for l in r.stderr.splitlines():
        m = re.match(r"FMN_STATS: allocs (\d+) ", l)
        if m: return int(m.group(1))
    return None


def loops(ctext):
    """the C functions of the fused loops: (comment, body)"""
    return [(m.group(1), m.group(2)) for m in re.finditer(r"^/\* c\d+ (\S*ListFuse\.listFuseLoop)[^\n]*\*/\n(.*?)^\}\n", ctext, flags=re.M | re.S)]


def program(a, t, env, tmp, name):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    d = os.path.join(tmp, name); project(d, [os.path.join(HERE, "src", name + ".elm")])
    p, n = compile_c(a, d, name, env, "rc.c")
    if p.returncode: t.fail("%s: compiler (FIRMIANA_KNOWN_CHECK=1): %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    p2, n2 = compile_c(a, d, name, env, "off.c", {"FIRMIANA_NO_LISTFUSE": "1"})
    if p2.returncode: t.fail("%s: compiler (FIRMIANA_NO_LISTFUSE=1): %s" % (name, (p2.stdout + p2.stderr)[-1500:]))
    want_n = COUNTS[name]
    if n is None or (want_n is not None and n != want_n): t.fail("%s: %s chains rewritten, expected %s" % (name, n, want_n))
    else: t.good("%s: %d chains rewritten" % (name, n))
    if n2 != 0 and not p2.returncode: t.fail("%s: FIRMIANA_NO_LISTFUSE=1 still rewrites %s" % (name, n2))
    crash = name in CRASHES
    legs = [("rc.c", "gcc", WARN, ""), ("rc.c", "clang", WARN, ""), ("rc.c", "gcc", WARN + SAN, "san"),
            ("rc.c", "gcc", WARN + ["-DFMN_DROP_ALL"], "dropall")] + ([("off.c", "gcc", WARN, "")] if not p2.returncode else [])
    for c, cc, flags, kind in legs:
        tag = "%s %s %s%s" % (name, c, cc, " " + kind if kind else "")
        r = build_run(t, d, c, cc, flags, env, tag)
        if r is None: continue
        got = "".join(l for l in r.stdout.splitlines(True) if not l.startswith(NOISE))
        if crash: got += "CRASH: %s\n" % crash_key_c(r.stderr)
        if crash != (r.returncode != 0): t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-600:]))
        elif got != want:
            diff = [(x, y) for x, y in zip(got.splitlines(), want.splitlines()) if x != y]
            t.fail("%s: output differs (%d/%d lines): %s" % (tag, len(got.splitlines()), len(want.splitlines()), diff[:4]))
        elif kind == "san" and not crash and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
            t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        elif kind == "dropall" and not crash and not any(l.startswith("FMN_DROP_ALL:") and " 0 bad, 0 live " in l for l in r.stderr.splitlines()):
            t.fail("%s: the FMN_DROP_ALL check: %s" % (tag, r.stderr[-300:]))
        else: t.good(tag)
    if not name.startswith("Fuse"): return
    ls = loops(open(os.path.join(d, "rc.c")).read())
    calls = [fn for fn, body in ls if "fmn_ap" in body]
    if not ls or calls: t.fail("%s: %d loops, fmn_ap in %d" % (name, len(ls), len(calls)))
    else: t.good("%s: %d loop functions, none calls a closure" % (name, len(ls)))
    if name != "FuseRange": return
    src = os.path.join(d, "src", name + ".elm")
    text = open(src).read()
    assert SIZE in text, name
    counts = []
    for k in (1, 2):
        open(src, "w").write(text.replace(SIZE, "\nsize =\n    %d\n" % (1000 * k), 1))
        pk, _ = compile_c(a, d, name, env, "s%d.c" % k)
        r = None if pk.returncode else build_run(t, d, "s%d.c" % k, "gcc", WARN + ["-DFMN_STATS"], env, "%s stats %d" % (name, k))
        counts.append(allocs(r) if r is not None and r.returncode == 0 else None)
    open(src, "w").write(text)
    if None in counts or counts[0] != counts[1]: t.fail("%s: allocations at size 1000 and 2000: %s" % (name, counts))
    else: t.good("%s: %d allocations at size 1000 and at 2000" % (name, counts[0]))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm, a.ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    env.pop("FIRMIANA_HOME", None)
    names = a.only.split(",") if a.only else list(COUNTS)
    t = Run()
    with tempfile.TemporaryDirectory(prefix="listfuse-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        for name in names:
            if a.golden: golden(a, t, env, tmp, name)
            else: program(a, t, env, tmp, name)
    print("listfuse: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
