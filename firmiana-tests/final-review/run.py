#!/usr/bin/env python3
"""REV-5: the programs of the last soundness review before the freeze (docs/notes/FINAL-REVIEW.md). Not a gate step yet.

  python3 firmiana-tests/final-review/run.py --elm B --elm-ref bin/elm0193 --elm-home H [--only Wide,Mix] [--builds asan,wasm] [--wasm] [-j 2] [--keep DIR]

src/: every program is compiled with FMN_STRICT_CHECKS=1 and FIRMIANA_CAPS_CHECK=1; each build prints what Elm 0.19.3 (with vecshim) prints, or, with
`REFERENCE: OFF` in the program, what the C of --no-rc prints; 0 objects live. Programs that import Concurrent run with 0, 1, 2, 8 and 16 workers,
also under TSan. findings/: programs that fail today; `FINDING` while they do, `REPAIRED` when they no longer do (neither counts as a failure).
Run it inside one memory-limited scope (MemoryMax=10G); --only and --builds cut it in parts. Last line: `final-review: N ok, M failures`."""
import argparse, concurrent.futures as cf, glob, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from norm import norm

CC = ["-std=gnu99", "-w", "-ffp-contract=off", "-fno-math-errno", "-DFMN_STATS"]; NA = ["-fno-strict-aliasing"]
BUILDS = {"asan": ("clang", ["-O0", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL"]), "dropall": ("tcc", ["-DFMN_DROP_ALL"]), "check": ("tcc", ["-DFMN_CHECK"]),
          "dropO1": ("gcc", ["-O1", "-DFMN_DROP_ALL"] + NA), "gcc": ("gcc", ["-O2"] + NA), "clang": ("clang", ["-O2"] + NA), "tsan": ("gcc", ["-O1", "-g", "-fsanitize=thread"]), "wasm": ("wasm", ["-O2"])}


def sh(cmd, limit=200, **kw):
    try: p = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=limit, **kw); return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired: return 999, "", "timeout"


def project(a, f, tmp):
    n = os.path.basename(f); m = n.rsplit(".", 1)[0]; d = os.path.join(tmp, m); text = open(f, encoding="utf-8").read(); os.makedirs(d + "/src"); os.makedirs(d + "/ref/src")
    for x in (d, d + "/ref"): shutil.copy(HERE + "/elm.json", x)
    shutil.copy(HERE + "/../vecshim/Vector.elm", d + "/ref/src")
    open(d + "/src/" + n, "w", encoding="utf-8").write(text.replace("TAIL(", "(")); open(d + "/ref/src/%s.elm" % m, "w", encoding="utf-8").write(text.replace("TAIL(", "identity ("))
    return n, m, d, text


def cc(d, src, exe, b):
    c, fl = BUILDS[b]
    if c == "wasm": return sh([os.environ["WASI_SDK_PATH"] + "/bin/clang", "--target=wasm32-wasip1"] + CC + fl + [src, "-o", exe, "-lm", "-Wl,-z,stack-size=8388608"], cwd=d)
    return sh([c] + CC + fl + ["-pthread", src, "-o", exe, "-lm"], cwd=d)


def reference(a, env, d, m, text):
    if "REFERENCE: OFF" in text:
        rc, so, se = sh(["gcc"] + CC + ["-O1", "-pthread", "norc.c", "-o", "ref.exe", "-lm"], cwd=d)
        return sh(["./ref.exe"], 60, cwd=d, env=dict(env, FMN_WORKERS="0"))[1]
    rc, so, se = sh([a.elm_ref, "make", "src/%s.elm" % m, "--output=m.js"], cwd=d + "/ref", env=env)
    if rc: return "ELM REFUSES " + (so + se)[-900:]
    return norm("".join(l for l in sh(["node", "--stack-size=3000", "-e", "require('./m.js').Elm.%s.init()" % m], 60, cwd=d + "/ref")[1].splitlines(True) if not l.startswith("Compiled in DEV mode")))


def program(a, env, tmp, f):
    n, m, d, text = project(a, f, tmp); out = []; mt = "import Concurrent" in text
    for tag, fl, more in (("on", "--rc", {"FIRMIANA_CAPS_CHECK": "1"}), ("norc", "--no-rc", {})):
        rc, so, se = sh([a.elm, "make", "src/" + n, "--output=%s.c" % tag, fl], cwd=d, env=dict(env, **more))
        if rc: return [(False, "%s %s: not compiled: %s" % (m, tag, (so + se)[-900:]))]
    want = reference(a, env, d, m, text)
    if not want or want.startswith("ELM REFUSES"): return [(False, "%s: no reference %s" % (m, want))]
    for b in BUILDS:
        if a.builds and b not in a.builds.split(",") or b == "wasm" and (not a.wasm or mt) or b == "tsan" and not mt: continue
        rc, so, se = cc(d, "on.c", b + ".exe", b)
        if rc: out.append((False, "%s %s: C compiler: %s" % (m, b, se[:600]))); continue
        for w in ("0", "1", "2", "8", "16") if mt else (None,):
            rc, so, se = sh(["wasmtime", b + ".exe"] if b == "wasm" else ["setarch", "-R", "./tsan.exe"] if b == "tsan" else ["./%s.exe" % b], 100, cwd=d, env=dict(env, FMN_WORKERS=w) if w else env)
            live = "0 bad, 0 live after the free" in se if b.startswith("drop") else " live 0 " in se
            good = rc == 0 and so == want and live and not re.search(r"WARNING: Thread|faults [1-9]", se)
            out.append((good, "%s %s%s: exit %d, %s, %s" % (m, b, " workers " + w if w else "", rc, "output ok" if so == want else "OUTPUT DIFFERS", se[-500:])))
    return out


DRIVER = '''static int drv(void) {
  %s *a = (%s *)fmn_alloc(sizeof(%s), FMN_TAG_BOX, 0); a->s0 = a->s1 = a->s2 = 0;
  %s *b = (%s *)fmn_alloc(sizeof(%s), FMN_TAG_BOX, 0); b->s0 = 0;
  fmn_ref x = %s(&%s.h, (fmn_s_p){ &a->h }), y = %s(&%s.h, (fmn_s_p){ &b->h });
  printf("same %%d\\n", fmn_vdb_thunk_same(x, y)); return 0; }
int main(void) { return fmn_run_main(drv); }
'''


def finding(a, env, tmp, f):
    n, m, d, text = project(a, f, tmp); lazy = "Html.Lazy" in text
    if lazy: shutil.copy(HERE + "/elm-browser.json", d + "/elm.json")
    rc, so, se = sh([a.elm, "make", "src/" + n, "--output=on.c", "--rc"], cwd=d, env=env)
    if rc: return [(True, "FINDING %s: refused: %s" % (m, (so + se)[-300:]))]
    if lazy:    # the two thunks of one polymorphic view, compared as the diff does it (no browser needed)
        c = open(d + "/on.c").read(); fs = list(dict.fromkeys(re.findall(r"(f\d+_lazy)\(v__oa", c))); clos = re.findall(r"fmn_ref u\d+ = \(&(clo\d+)\.h\);\n    fmn_dup", c); bs = re.findall(r"(fmn_o_Si\w+) \*o\d+ = ", c)
        if len(fs) != 2 or len(clos) != 2 or len(bs) != 2: return [(True, "REPAIRED? %s: the C has another form" % m)]
        open(d + "/on.c", "w").write(c[:c.rindex("int main(void)")] + DRIVER % (bs[0], bs[0], bs[0], bs[1], bs[1], bs[1], fs[0], clos[0], fs[1], clos[1]))
        rc, so, se = cc(d, "on.c", "asan.exe", "asan"); rc, so, se = sh(["./asan.exe"], cwd=d, env=dict(env, ASAN_OPTIONS="detect_leaks=0")); ok = rc == 0
    else: want = reference(a, env, d, m, text); cc(d, "on.c", "asan.exe", "asan"); rc, so, se = sh(["./asan.exe"], cwd=d, env=env); ok = rc == 0 and so == want
    return [(True, "REPAIRED %s" % m if ok else "FINDING %s: exit %d %s" % (m, rc, " ".join(re.findall(r"ERROR: [^\n]{0,90}", se)[:1])))]


def main():
    ap = argparse.ArgumentParser()
    for x in ("--elm", "--elm-ref", "--elm-home"): ap.add_argument(x, required=True)
    for x in ("--only", "--builds", "--keep"): ap.add_argument(x)
    ap.add_argument("--wasm", action="store_true"); ap.add_argument("-j", type=int, default=2); a = ap.parse_args(); a.elm = os.path.abspath(a.elm); a.elm_ref = os.path.abspath(a.elm_ref)
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env.update(ELM_HOME=os.path.abspath(a.elm_home), FMN_STRICT_CHECKS="1", ASAN_OPTIONS="detect_leaks=1")
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="final-review-", dir=a.keep or os.environ.get("TMPDIR")); ok = bad = 0; pick = lambda f: not a.only or os.path.basename(f).rsplit(".", 1)[0] in a.only.split(",")
    jobs = [(program, f) for f in sorted(glob.glob(HERE + "/src/*.*")) if pick(f)] + [(finding, f) for f in sorted(glob.glob(HERE + "/findings/*.elm")) if pick(f)]
    with cf.ThreadPoolExecutor(a.j) as ex:
        for rs in ex.map(lambda j: j[0](a, env, tmp, j[1]), jobs):
            for good, msg in rs:
                ok += good; bad += not good
                if not good or msg.startswith(("FINDING", "REPAIRED")): print(("" if good else "FAIL ") + msg.replace("\n", " | "), flush=True)
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    print("final-review: %d ok, %d failures" % (ok, bad)); return 1 if bad else 0


if __name__ == "__main__": sys.exit(main())
