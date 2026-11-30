"""W3 (docs/WASM-DESIGN.md section 9, W3 wire format): the typed array cases of wasm-ports.

w3/src/W3Vec.fic is built twice as a reactor: `make --output=W3Vec.mjs` (the release build) and `make --rc --output=W3Vecd.mjs`, whose
reactor unit (W3Vecd.reactor.c, beside the program's C) is compiled again with -DFIC_STATS -DFIC_DROP_ALL. w3/run_w3.mjs runs every
check on both; the counted run ends the program through the test export fic_wasm_finish and needs `FIC_DROP_ALL: 0 objects checked`.
Each `ok` or `FAIL` line of a run is one case."""
import glob, os, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
DRIVER = os.path.join(HERE, "run_w3.mjs")
STACK = 8 * 1024 * 1024


def build(elm, elm_home, tmp):
    """(release NAME.mjs, (counted NAME.mjs, counted .wasm)), or (None, message)"""
    proj = os.path.join(tmp, "w3")
    shutil.copytree(HERE, proj, ignore=shutil.ignore_patterns("elm-stuff", "*.py", "*.mjs", "__pycache__"))
    env = dict(os.environ, ELM_HOME=elm_home)
    outs = {}
    for key, out, extra in (("rel", os.path.join(proj, "out", "W3Vec.mjs"), []), ("rc", os.path.join(proj, "out", "W3Vecd.mjs"), ["--rc"])):
        p = subprocess.run([os.path.abspath(elm), "make", "src/W3Vec.fic"] + extra + ["--output=" + out], cwd=proj, env=env, capture_output=True)
        if p.returncode != 0 or not os.path.exists(out):
            return None, (p.stdout + p.stderr).decode()[-600:]
        outs[key] = out
    glue = [g for g in glob.glob(os.path.join(proj, "**", "W3Vecd*.reactor.c"), recursive=True)]
    if len(glue) != 1:
        return None, "the reactor unit of the --rc build: %r" % glue
    sdk = os.environ["WASI_SDK_PATH"]
    counted = os.path.join(proj, "out", "W3Vecd_counted.wasm")
    p = subprocess.run([os.path.join(sdk, "bin", "clang"), "--target=wasm32-wasip1", "--sysroot=" + os.path.join(sdk, "share", "wasi-sysroot"),
                        "-std=c99", "-ffp-contract=off", "-O1", "-DFIC_NO_BIG_STACK", "-DFIC_STATS", "-DFIC_DROP_ALL", "-mexec-model=reactor",
                        "-Wl,--stack-first", "-Wl,-z,stack-size=%d" % STACK, "-Wl,--max-memory=4294967296", glue[0], "-o", counted, "-lm"],
                       cwd=os.path.dirname(glue[0]), capture_output=True)
    if p.returncode != 0:
        return None, (p.stdout + p.stderr).decode()[-600:]
    return (outs["rel"], (outs["rc"], counted)), ""


def run(built):
    """[(ok, what, detail)] for both builds"""
    res = []
    for label, args in (("", [built[0]]), ("counted: ", list(built[1]))):
        base = {k: v for k, v in os.environ.items() if not k.startswith("FIC_")}
        try:
            r = subprocess.run(["node", DRIVER] + args, env=base, capture_output=True, timeout=600)
        except subprocess.TimeoutExpired:
            res.append((False, "w3 %stimeout" % label, "")); continue
        lines = r.stdout.decode().splitlines()
        cases = [l for l in lines if l.startswith("ok   ") or l.startswith("FAIL ")]
        mine = []
        for l in cases:
            what, _, detail = l[5:].partition("  ")
            mine.append((l.startswith("ok   "), "w3 " + label + what, detail))
        res += mine
        if r.returncode != 0 and all(c[0] for c in mine):
            res.append((False, "w3 %sdriver" % label, "exit %d\n%s\n%s" % (r.returncode, r.stdout.decode()[-600:], r.stderr.decode()[-600:])))
    return res
