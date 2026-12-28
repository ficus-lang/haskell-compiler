#!/usr/bin/env python3
"""REV-1 (docs/notes/CLO-REVIEW.md): the programs of the review of CLO-RET (CR-1 to CR-4) and KNOWN-CLO.

  python3 firmiana-tests/clo-review/run.py --elm B --elm-ref bin/elm0193 --elm-home H [--only Typed,..] [--quick] [--no-wasm] [--src DIR] [--keep DIR]

Each .elm program: the output of Elm 0.19.3 under node is the reference (with `REFERENCE: NO_KNOWN` in it: the C of --no-rc without Known). The C of `make --rc` with the passes and with each off switch, and of
--no-rc, must print the same, with 0 objects live at the end; the C with the passes also with clang, ASan + UBSan, FMN_DROP_ALL and FMN_CHECK, and as WebAssembly under
wasmtime (WASI_SDK_PATH; not the program with ports). Const, Consts and Switch are findings 1 and 3, repaired in CLO-FIX1; Tails and deep/Deep.elm finding 2. Gate step clorev.
Run it inside one systemd-run scope with a memory limit. Last line: `clo-review: N ok, M failures`."""
import argparse, concurrent.futures as cf, glob, os, re, shutil, subprocess, sys, tempfile
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
SW = ["NO_CLORET", "NO_CLOSLOTS", "NO_UNBOXC", "NO_INLINEMATCH", "NO_KNOWN_CAPS"]
CC = ["-std=gnu99", "-w", "-ffp-contract=off", "-DFMN_STATS"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_UNBOX_CHECK"]
FULL = [("gcc -O2", "gcc", ["-O2"]), ("clang -O2", "clang", ["-O2"]), ("asan", "gcc", SAN), ("dropall", "gcc", ["-O1", "-DFMN_DROP_ALL"]),
        ("check", "gcc", ["-O1", "-DFMN_CHECK"])]


def sh(cmd, limit=600, **kw):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=limit, **kw)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 999, "", "timeout"


def deep(a, env, proj, tmp, report):
    """finding 2 (deep/Deep.elm): 16 M tail calls through function values with a result of 24 bytes use no C stack: 24 bytes a step are the
    closures on the heap. WebAssembly has no tail calls: there 5,000 steps, which neither elmficINTEG37e nor FIRMIANA_NO_CLOSLOTS=1 reached"""
    text = open(os.path.join(HERE, "deep", "Deep.elm")).read()
    for name, n in (("Deep", 16000000), ("Deep5000", 5000)):
        with open(os.path.join(proj, "src", name + ".elm"), "w") as f: f.write(text.replace("module Deep ", "module %s " % name).replace("16000000", str(n)))
    rc, so, se = sh([os.path.abspath(a.elm), "make", "src/Deep.elm", "--output=Deep.c", "--rc"], cwd=proj, env=env)
    if rc: return report(False, "Deep compiles", so + se)

    def native(cc):
        exe = os.path.join(tmp, "deep." + cc)
        rc, so, se = sh([cc, "-std=gnu99", "-w", "-ffp-contract=off", "-O2", "Deep.c", "-o", exe, "-lm", "-lpthread"], cwd=proj)
        return (rc, so, se) if rc else sh(["/usr/bin/time", "-f", "%M KB", exe], 120)
    with cf.ThreadPoolExecutor(2) as ex: rs = list(ex.map(native, ("gcc", "clang")))
    for cc, (rc, so, se) in zip(("gcc", "clang"), rs):
        kb = re.findall(r"^(\d+) KB$", se, re.M)
        size = int(kb[-1]) * 1024 / 16e6 if kb else 0
        report(rc == 0 and so == "r: [24000002,-24000000]\n" and 0 < size < 32, "Deep %s: 16 M steps, %.0f bytes a step" % (cc, size), "exit %d %s %s" % (rc, so[:200], se[-300:]))
    if a.wasm: report(*wasm(a, env, proj, "Deep5000", "r: [7502,-7500]\n"))


def wasm(a, env, proj, name, want):
    rc, so, se = sh([os.path.abspath(a.elm), "make", "src/%s.elm" % name, "--rc", "--target=wasm", "--output=%s.wasm" % name], cwd=proj, env=env)
    if rc: return False, name + " wasm compiles", so + se
    rc, so, se = sh([os.environ.get("WASMTIME", "wasmtime"), "run", name + ".wasm"], 120, cwd=proj)
    return rc == 0 and so == want, name + " wasm", "exit %d %s %s" % (rc, so[:300], se[-300:])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only"); ap.add_argument("--quick", action="store_true"); ap.add_argument("--src", default=os.path.join(HERE, "src")); ap.add_argument("--keep"); ap.add_argument("--no-wasm", action="store_true")
    a = ap.parse_args(); a.wasm = not a.no_wasm and bool(os.environ.get("WASI_SDK_PATH"))
    js = os.path.join(HERE, "..", "effects2", "ref", "run.js")
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env["ELM_HOME"] = os.path.abspath(a.elm_home)
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="run-", dir=a.keep or os.environ.get("TMPDIR"))
    proj = os.path.join(tmp, "p"); os.makedirs(proj)
    shutil.copy(os.path.join(HERE, "elm.json"), proj); shutil.copytree(a.src, os.path.join(proj, "src"))
    count = {"ok": 0, "bad": 0}

    def report(ok, what, detail=""):
        count["ok" if ok else "bad"] += 1
        if not ok or a.keep: print(("ok   " if ok else "FAIL ") + what + ("" if ok else "  " + detail.replace("\n", " | ")[-600:]), flush=True)

    def build(name, tag, cc, flags, c):
        exe = os.path.join(tmp, name + "." + re.sub(r"\W+", "", tag))
        rc, so, se = sh([cc] + CC + flags + [c, "-o", exe, "-lm", "-lpthread"], cwd=proj)
        if rc: return None, se
        return sh([exe], 120, cwd=proj, env=dict(env, ASAN_OPTIONS="detect_leaks=1", **ports(name))), None

    def ports(name):        # the incoming messages of a program with ports
        f = os.path.join(proj, "src", name + ".in")
        return {"FMN_PORTS_IN": f} if os.path.exists(f) else {}

    def judge(name, tag, want, r, err, live):
        if r is None: return report(False, name + " " + tag + " builds", err)
        rc, so, se = r
        ok = rc == 0 and so == want and (not live or " live 0 " in se)
        if tag.startswith("dropall"): ok = ok and re.search(r"0 bad, 0 live after the free", se) is not None
        d = next((i for i, (x, y) in enumerate(zip(so.splitlines(), want.splitlines())) if x != y), None)
        diff = "" if so == want else "%d lines, want %d" % (so.count("\n"), want.count("\n")) if d is None else "line %d: %s WANT %s" % (d, so.splitlines()[d][:200], want.splitlines()[d][:200])
        report(ok, name + " " + tag, "exit %d %s %s" % (rc, diff, se[-300:]))

    names = [n for n in a.only.split(",") if n != "Deep"] if a.only else sorted(os.path.basename(p)[:-4] for p in glob.glob(a.src + "/*.elm") if "\nmain" in open(p).read())
    for name in names:
        src = "src/%s.elm" % name
        own = "REFERENCE: NO_KNOWN" in open(os.path.join(proj, src)).read()
        ref = "ref-%s.%s" % (name, "c" if own else "js")
        rc, so, se = sh([os.path.abspath(a.elm if own else a.elm_ref), "make", src, "--output=" + ref] + (["--no-rc"] if own else []), cwd=proj,
                        env=dict(env, FIRMIANA_NO_KNOWN="1", FIRMIANA_NO_INLINE="1", **{"FIRMIANA_" + s: "1" for s in SW}))
        if rc: report(False, name + " compiles for the reference", se); continue
        if own: (rc, so, se), _ = build(name, "ref", "gcc", ["-O1"], ref)
        elif ports(name): rc, so, se = sh(["node", js, os.path.join(proj, ref), name], cwd=proj, env=dict(env, **ports(name)))
        else: rc, so, se = sh(["node", "--stack-size=900", "-e", "require('./%s').Elm.%s.init()" % (ref, name)], cwd=proj)
        want = "".join(l for l in so.splitlines(True) if not l.startswith("Compiled in DEV mode"))
        if rc or not want: report(False, name + " runs for the reference", se); continue
        cs, texts, jobs = {}, {}, []
        for tag in ["on"] + SW + ["ALL", "no-rc"]:
            more = {"FIRMIANA_" + s: "1" for s in ([tag] if tag in SW else SW if tag == "ALL" else [])}
            out = "%s-%s.c" % (name, tag)
            rc, so, se = sh([os.path.abspath(a.elm), "make", src, "--output=" + out, "--no-rc" if tag == "no-rc" else "--rc"], cwd=proj, env=dict(env, **more))
            if rc: report(False, "%s %s compiles" % (name, tag), so + se)
            else: cs[tag] = out
        for tag, c in cs.items():
            t = open(os.path.join(proj, c)).read()
            if t in texts:
                if a.keep: print("same C: %s %s = %s" % (name, tag, texts[t]))
                continue
            texts[t] = tag
            for what, cc, flags in ([FULL[0], FULL[2]] if a.quick else FULL) if tag == "on" else [("gcc -O1", "gcc", ["-O1"])]:
                jobs.append((tag, what, cc, flags, c))
        with cf.ThreadPoolExecutor(2) as ex:
            rs = list(ex.map(lambda j: (j, build(name, j[1] + j[0], j[2], j[3], j[4])), jobs))
        for (tag, what, cc, flags, c), (r, err) in rs: judge(name, what + " " + tag, want, r, err, tag != "no-rc")
        if a.wasm and not ports(name): report(*wasm(a, env, proj, name, want))
    if (not a.only and a.src == os.path.join(HERE, "src")) or "Deep" in (a.only or "").split(","): deep(a, env, proj, tmp, report)
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    print("clo-review: %d ok, %d failures" % (count["ok"], count["bad"]))
    return 1 if count["bad"] else 0


if __name__ == "__main__":
    sys.exit(main())
