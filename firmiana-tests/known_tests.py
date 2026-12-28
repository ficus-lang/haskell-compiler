#!/usr/bin/env python3
"""H16 tests of M.Known (K3, K4 of docs/H16-DESIGN.md section 3.1): every program in firmiana-tests/known*/ (expected output = Elm 0.19.3
`expected/<name>.out`) is compiled with --rc in four settings - pass on with FIRMIANA_KNOWN_CHECK=1 (scope checker), pass off
(FIRMIANA_NO_KNOWN=1), pass on without expansion (FIRMIANA_KNOWN_NO_EXPAND=1), pass on with a tiny budget (FIRMIANA_KNOWN_BUDGET=20, FIRMIANA_KNOWN_SPEC_BUDGET=20), pass on without specialization (FIRMIANA_KNOWN_NO_SPEC=1) - and each result is
built with gcc under AddressSanitizer + UBSan (no pool) and with -O2, run, and compared with the expected output; a counted run must end with 0
live objects.

  python3 firmiana-tests/known_tests.py --elm bin/elmficNN --elm-home H [--only known3,known4] [-j 2]   exit 1 on any failure"""
import argparse, os, queue, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
RT = os.path.join(HERE, "..", "..", "targets", "c")
sys.path.insert(0, HERE); import safepath  # noqa: E402
SAFE = safepath.safe()
SETTINGS = [("on+check", {"FIRMIANA_KNOWN_CHECK": "1"}), ("off", {"FIRMIANA_NO_KNOWN": "1"}),
            ("no-expand", {"FIRMIANA_KNOWN_NO_EXPAND": "1"}), ("budget20", {"FIRMIANA_KNOWN_BUDGET": "20", "FIRMIANA_KNOWN_SPEC_BUDGET": "20", "FIRMIANA_KNOWN_CHECK": "1"}),
            ("no-spec", {"FIRMIANA_KNOWN_NO_SPEC": "1", "FIRMIANA_KNOWN_CHECK": "1"}),
            ("no-lifted", {"FIRMIANA_NO_LIFTED_INLINE": "1", "FIRMIANA_KNOWN_CHECK": "1"}),
            ("no-ident", {"FIRMIANA_NO_IDENT": "1", "FIRMIANA_KNOWN_CHECK": "1"}),
            ("no-spine", {"FIRMIANA_S2_NO_SPINE": "1", "FIRMIANA_KNOWN_CHECK": "1"}),
            ("no-inline2", {"FIRMIANA_NO_INLINE2": "1", "FIRMIANA_KNOWN_CHECK": "1"}),
            # H16 W7a (rule 2): the rule on with its checks, off, without filler forwarding, without Vector leaves (the rule is on by default after the gates)
            ("unbox", {"FIRMIANA_S2_UNBOX_ACYCLIC": "1", "FIRMIANA_UNBOX_CHECK": "1", "FIRMIANA_KNOWN_CHECK": "1"}),
            ("no-unbox", {"FIRMIANA_S2_NO_UNBOX": "1", "FIRMIANA_KNOWN_CHECK": "1"}),
            ("no-unbox-ident", {"FIRMIANA_S2_UNBOX_ACYCLIC": "1", "FIRMIANA_S2_NO_UNBOX_IDENT": "1", "FIRMIANA_UNBOX_CHECK": "1"}),
            ("unbox-novec", {"FIRMIANA_S2_UNBOX_ACYCLIC": "1", "FIRMIANA_S2_UNBOX_NOVEC": "1", "FIRMIANA_UNBOX_CHECK": "1"})]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
CHECK = ["-DFMN_UNBOX_CHECK"]                          # W7a: the sentinel count must be back at FMN_IMMORTAL at the end of a program that has workers


# KNOWN-OWN: compiled only, under the closedness check: `view = page picture` is moved out of `main` (the step dom runs it against Elm)
COMPILES = [("dom/keyed", "KStale.elm")]


def make(a, home, d, main, env):
    return subprocess.run([SAFE, os.path.abspath(a.elm), "make", "src/" + main, "--output=x.c", "--rc"], cwd=d, capture_output=True, env=dict(os.environ, ELM_HOME=home, **env))


def compiles(a, home, tmp, folder, main):
    d = os.path.join(tmp, main); shutil.copytree(os.path.join(HERE, folder), d, ignore=shutil.ignore_patterns("elm-stuff"))
    p = make(a, home, d, main, {"FIRMIANA_KNOWN_CHECK": "1"})
    return ["ok   %s/%s compiles" % (folder, main) if p.returncode == 0 else "FAIL %s/%s: compiler exit %d\n%s" % (folder, main, p.returncode, (p.stdout + p.stderr).decode()[-500:])]


def case(a, home, tmp, n, label, env):
    """the lines of one program in one setting"""
    lines = []
    want = open(os.path.join(HERE, "expected", n + ".out"), encoding="utf-8").read()
    main = sorted(f for f in os.listdir(os.path.join(HERE, n, "src")) if f.endswith(".fmn"))[0]
    d = os.path.join(tmp, n + "_" + label); shutil.copytree(os.path.join(HERE, n), d, ignore=shutil.ignore_patterns("elm-stuff"))
    p = make(a, home, d, main, env)
    if p.returncode != 0: return ["FAIL %s [%s]: compiler exit %d\n%s" % (n, label, p.returncode, (p.stdout + p.stderr).decode()[-500:])]
    for tag, flags in (("san", SAN + ["-DFMN_STATS"] + CHECK), ("O2", ["-O2", "-DFMN_STATS"] + CHECK)):
        exe = os.path.join(d, "x_" + tag)
        b = subprocess.run(["gcc", "-std=c99", "-ffp-contract=off", "-w", *flags, "-I", RT, os.path.join(d, "x.c"), "-o", exe, "-lm"], capture_output=True)
        if b.returncode != 0: lines.append("FAIL %s [%s] %s: gcc %s" % (n, label, tag, b.stderr.decode()[-300:])); continue
        r = subprocess.run([exe], capture_output=True); got = r.stdout.decode("utf-8", "replace"); err = r.stderr.decode("utf-8", "replace")
        live0 = any(" live 0 " in l and l.startswith("FMN_STATS") for l in err.splitlines())
        if r.returncode != 0 or got != want or not live0:
            lines.append("FAIL %s [%s] %s: exit %d, output %s, live0 %s\n%s" % (n, label, tag, r.returncode, "same" if got == want else "DIFFERS", live0, err[-300:]))
        else: lines.append("ok   %s [%s] %s" % (n, label, tag))
    shutil.rmtree(d, ignore_errors=True)
    return lines


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--only", default=""); ap.add_argument("--settings", default=""); ap.add_argument("-j", "--jobs", type=int, default=1)
    a = ap.parse_args()
    names = [n for n in sorted(os.listdir(HERE)) if n.startswith("known") and os.path.isdir(os.path.join(HERE, n, "src"))]
    if a.only: names = [n for n in names if n in a.only.split(",")]
    settings = [x for x in SETTINGS if not a.settings or x[0] in a.settings.split(",")]
    tmp = tempfile.mkdtemp(dir=os.environ.get("TMPDIR") or os.environ.get("CLAUDE_CODE_TMPDIR"))
    # one package home per worker: two compilers must not write the same one at once
    homes = queue.Queue()
    for i in range(a.jobs):
        homes.put(a.elm_home if i == 0 else shutil.copytree(a.elm_home, os.path.join(tmp, "home%d" % i), symlinks=True))

    def held(f, *args):
        home = homes.get()
        try: return f(a, home, tmp, *args)
        finally: homes.put(home)

    with ThreadPoolExecutor(a.jobs) as pool:
        runs = [pool.submit(held, case, n, label, env) for n in names for label, env in settings]
        runs += [pool.submit(held, compiles, folder, main) for folder, main in COMPILES if not a.only]
        bad = ok = 0
        for r in runs:
            for line in r.result():
                print(line, flush=True); ok += line.startswith("ok"); bad += line.startswith("FAIL")
    shutil.rmtree(tmp, ignore_errors=True)
    print("known_tests: %d ok, %d failed" % (ok, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
