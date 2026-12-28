#!/usr/bin/env python3
"""VEC-REC slice 3 (Firmiana.Mono.Rc.TakeSet, Firmiana.Mono.TakeCheck; docs/notes/VEC-REC.md): `Vector.get i v`, then `Vector.set i x v`.

  python3 firmiana-tests/takeset/run.py --elm bin/elmficNN --elm-home H

  takes      which functions of Takeset.fmn take the element out of the vector: those named y..., none of those named n...
  output     expected/takeset.out (Elm 0.19.3 with vecshim): gcc and clang -O2 (0 live), gcc with FMN_DROP_ALL (0 bad, 0 live), gcc
             ASan+UBSan without the pool, --no-rc, and FIRMIANA_NO_TAKE=1
  copies     Copies.fmn, 2,000 updates of a vector inside an element for each of six forms: a few copies for the shared vectors at the
             start with the rule, one for each update without takes. The same with 4,000 updates: the number does not grow
  faults     every fault of FIRMIANA_RC_MUTATE=aN in Takeset.fmn is reported, and by TakeCheck itself, not only by the counts (they are also in
             rccheck_faults.py)
"""
import argparse, os, re, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
TAKES = ["yAfter", "yCell", "yEmpty", "yField", "yLet", "yLiteral", "yNested", "yNode", "yPaths", "yRow"]
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--"] if shutil.which("systemd-run") and os.environ.get("XDG_RUNTIME_DIR") else []
CHECKS = 13      # the run fails when fewer checks than this are made


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    a = ap.parse_args()
    elm = os.path.abspath(a.elm); ok = []; bad = []
    tmp = tempfile.mkdtemp(dir=os.environ.get("TMPDIR"), prefix="takeset-")
    pool = ThreadPoolExecutor(2)

    def say(good, what, detail=""):
        (ok if good else bad).append(what)
        if not good: print("FAIL %s %s" % (what, detail))

    def project(name):
        d = os.path.join(tmp, name); shutil.copytree(HERE, d, ignore=shutil.ignore_patterns("elm-stuff", "run.py")); return d

    def make(d, mod, out, *flags, **more):
        env = dict(os.environ, ELM_HOME=a.elm_home, **more)
        return subprocess.run([elm, "make", "src/%s.fmn" % mod, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True, timeout=300)

    def run(d, cc, flags, c, exe):
        b = subprocess.run([cc, *WARN, *flags, c, "-o", exe, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
        if b.returncode or b.stderr: return None, b.stderr[-400:]
        r = subprocess.run([*CAP, os.path.join(d, exe)], cwd=d, capture_output=True, text=True, timeout=120)
        return (r.stdout, r.stderr) if r.returncode == 0 else (None, "exit %d %s" % (r.returncode, r.stderr[-400:]))

    try:
        d = project("p")
        p = make(d, "Takeset", "on.c", "--rc", FIRMIANA_RC_DUMP="Takeset.")
        say(p.returncode == 0, "compile", (p.stdout + p.stderr)[-600:])
        got = set(); name = None
        for line in p.stderr.splitlines():
            m = re.search(r"clone c\d+ +def: author/project:Takeset\.(\S+)", line)
            if m: name = m.group(1)
            elif "Kernel elm/core:Vector.unsafeTake" in line: got.add(name)
        say(sorted(got) == TAKES, "takes", "missing %s, too many %s" % (sorted(set(TAKES) - got), sorted(got - set(TAKES))))
        for out, flags, env in (("norc.c", ["--no-rc"], {}), ("off.c", ["--rc"], {"FIRMIANA_NO_TAKE": "1"})):
            p = make(d, "Takeset", out, *flags, **env); say(p.returncode == 0, "compile " + out, (p.stdout + p.stderr)[-600:])
        want = open(os.path.join(HERE, "..", "expected", "takeset.out"), encoding="utf-8").read()
        builds = [("gcc", ["-O2", "-DFMN_STATS"], "on.c", r" live 0 "), ("clang", ["-O2", "-DFMN_STATS"], "on.c", r" live 0 "), ("gcc", SAN, "on.c", None),
                  ("gcc", ["-O1", "-DFMN_DROP_ALL"], "on.c", r"FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free"),
                  ("gcc", ["-O1"], "norc.c", None), ("gcc", ["-O2", "-DFMN_STATS"], "off.c", r" live 0 ")]
        for (cc, flags, c, line), (out, err) in zip(builds, pool.map(lambda t: run(d, t[1][0], t[1][1], t[1][2], "x%d" % t[0]), enumerate(builds))):
            say(out == want and (line is None or re.search(line, err or "")), "output %s %s %s" % (c, cc, " ".join(flags[:2])), err if out is None else "differs" if out != want else err[-300:])

        src = open(os.path.join(HERE, "copies", "Copies.fmn")).read()
        assert src.count("loop 2000 ") == 1
        copied = {}
        for name, n, env in (("Con", 2000, {}), ("Coff", 2000, {"FIRMIANA_NO_TAKE": "1"}), ("Cmore", 4000, {})):
            open(os.path.join(d, "src", name + ".fmn"), "w").write(src.replace("module Copies", "module " + name).replace("loop 2000 ", "loop %d " % n))
            p = make(d, name, name + ".c", "--rc", **env)
            copied[name] = run(d, "gcc", ["-O2", "-DFMN_STATS"], name + ".c", name) if p.returncode == 0 else (None, p.stdout + p.stderr)
        say(copied["Con"][0] is not None and copied["Con"][0] == copied["Coff"][0], "copies: output", str(copied)[-400:])
        num = {k: int((re.search(r"^FMN_STATS: .* copied (\d+)", v[1] or "", re.M) or [0, -1])[1]) for k, v in copied.items()}
        say(0 <= num["Con"] < 150 and num["Coff"] > 6 * 1990 and 0 <= num["Cmore"] < num["Con"] + 30, "copies", str(num))

        # the faults: which are not reported by the check of the takes
        n, by_counts, missed, done = 0, 0, [], False
        while not done:
            ds = [d, os.path.join(tmp, "p2")]
            if n == 0: shutil.copytree(d, ds[1])
            for k, p in zip((n, n + 1), pool.map(lambda t: make(t[1], "Takeset", "m.c", "--rc", FIRMIANA_RC_MUTATE="a%d" % t[0]), ((n, ds[0]), (n + 1, ds[1])))):
                text = p.stdout + p.stderr
                if "there is no take fault number" in text: done = True; break
                if p.returncode == 0 or "rc check:" not in text: missed.append(k)
                elif "after the take of an element" not in text: by_counts += 1
            else: n += 2; continue
            n = k
        say(n >= 45 and not missed and by_counts == 0, "faults", "%d faults, accepted: %s, %d reported by the counts only" % (n, missed, by_counts))

        ran = len(ok) + len(bad)
        if ran < CHECKS: say(False, "checks", "%d run, at least %d expected" % (ran, CHECKS))
        print("takeset: %d ok, %d failures; copies %d, %d without takes; %d faults" % (len(ok), len(bad), num["Con"], num["Coff"], n))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
