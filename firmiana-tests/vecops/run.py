#!/usr/bin/env python3
"""VEC-OPS (Firmiana.Mono.CGen.VecOps): the range test of Vector.get / update as one unsigned compare, and the copy loop as one memcpy.
Gate step `vecops`.

src/VecOps.fmn prints copies (whole, clipped at either end, out of range, shared destination, the same vector on both sides, Word8 and
Int elements, parameters in another order) and get / update / set at indices from minBound to maxBound. Every output equals that of the
build under FIRMIANA_NO_VECOPS=1: gcc and clang -O2, gcc with ASan/UBSan, -DFMN_CHECK and -DFMN_STATS (0 live objects), without --rc,
and --target=wasm (--no-wasm: none). The C has both copy loops and the unsigned tests; under the switch it has neither.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--no-wasm]
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "vecview"))
sys.dont_write_bytecode = True
from run import CAP, ELM_JSON, RT, SAN, WARN, Run, compile_, output, stat     # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true")
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm); a.safe = os.path.abspath(a.safe)
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)
    env = dict(os.environ, PATH=path, ELM_HOME=os.path.abspath(a.elm_home))
    env.pop("FIRMIANA_NO_VECOPS", None)
    off = dict(env, FIRMIANA_NO_VECOPS="1")
    tmp = tempfile.mkdtemp(prefix="vecops-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    t = Run()
    d = os.path.join(tmp, "p")
    os.makedirs(os.path.join(d, "src"))
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f, indent=4)
    shutil.copy(os.path.join(HERE, "src", "VecOps.fmn"), os.path.join(d, "src"))
    outs = [("off.c", ["--rc"], off), ("rc.c", ["--rc"], env), ("norc.c", [], env)]
    if not a.no_wasm: outs += [("rc.wasm", ["--rc", "--target=wasm"], env)]
    built = set()
    for out, flags, e in outs:
        rc, text = compile_(a, e, d, "src/VecOps.fmn", out, flags)
        if rc: t.fail("VecOps %s: compiler %s" % (out, text[-600:]))
        else: built.add(out)
    def ctext(f): return open(os.path.join(d, f)).read() if f in built else ""
    copies = lambda s: s.count("/* vecops: the copy loop")
    unsigned = lambda s: len(re.findall(r"= \(\(uint64_t\)\(", s))
    t.test(copies(ctext("rc.c")) == 2 and unsigned(ctext("rc.c")) > 0, "C: two copy loops and the unsigned range tests",
           "copies %d, unsigned %d" % (copies(ctext("rc.c")), unsigned(ctext("rc.c"))))
    t.test(copies(ctext("off.c")) == 0 and unsigned(ctext("off.c")) == 0, "C: neither under FIRMIANA_NO_VECOPS=1")

    def run(label, c, cc, flags, want):
        exe = os.path.join(d, label)
        p = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm", "-lpthread"], capture_output=True, text=True)
        if p.returncode or p.stderr.strip():
            t.fail("%s: %s %s" % (label, cc, p.stderr[-600:])); return None
        r = subprocess.run(CAP + [exe], capture_output=True, text=True, env=env)
        if want is None:
            t.test(r.returncode == 0, label + ": runs", "%d %s" % (r.returncode, r.stderr[-300:])); return output(r)
        t.test(r.returncode == 0 and output(r) == want, label + ": the output of the switch-off build", "%d %s" % (r.returncode, output(r)[-300:]))
        return r

    if "off.c" in built:
        want = run("off", "off.c", "gcc", WARN, None)
        if want is not None:
            t.test(len(want.splitlines()) == 54, "54 lines", str(len(want.splitlines())))
            run("gcc", "rc.c", "gcc", WARN, want)
            if shutil.which("clang"): run("clang", "rc.c", "clang", [f for f in WARN], want)
            r = run("san", "rc.c", "gcc", WARN + SAN + ["-DFMN_CHECK"], want)
            if r is not None: t.test(stat(r.stderr, "live") == 0, "san: 0 live objects", str(stat(r.stderr, "live")))
            run("norc", "norc.c", "gcc", WARN, want)
            if "rc.wasm" in built:
                r = subprocess.run(["wasmtime", "run", os.path.join(d, "rc.wasm")], capture_output=True, text=True)
                t.test(r.returncode == 0 and output(r) == want, "wasm: the output of the switch-off build", r.stderr[-300:])
    shutil.rmtree(tmp, ignore_errors=True)
    print("vecops: %d ok, %d failures" % (t.ok, t.bad))
    sys.exit(1 if t.bad else 0)


main()
