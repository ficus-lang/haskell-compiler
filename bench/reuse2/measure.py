#!/usr/bin/env python3
"""REUSE-2: cycles and instructions of the test programs with each slice on and off.

    python3 bench/reuse2/measure.py --compiler BIN --work DIR [--only a,b] [--rounds 5] [--configs off,d,da,all]

Each program is compiled once per configuration (the switches of the compiler, below), in a copy of its project under DIR, and
run ROUNDS times, the configurations in turn (never two programs at once); `perf stat` gives cycles:u and instructions:u, the
least of the rounds is printed. The output of every configuration must be equal to that of `off`, and to `expected.txt` where a
program has one. Run it inside one `systemd-run --user --scope -p MemoryMax=10G -p MemorySwapMax=0`.

Programs: bench/morphic (the paper's inputs, from bench/ref in the workspace), binary-trees 18 and n-body 5000000 of bench/clbg,
bench/reuse2/dict-insert (10^6 Dict.insert), dict-remove (the same and 900,000 Dict.remove) and set-window (a Set of
2,000,000 keys, then 1,500,000 times one in and one out)."""
import argparse, hashlib, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(REPO, "bench", "morphic"))
import build as morphic                                                    # the cases and input files of bench/morphic/build.py

OFF = {"FIRMIANA_NO_VOLATILE_LOADS": "1", "FIRMIANA_NO_REUSE_TREES": "1", "FIRMIANA_BORROW_REUSE": "0"}
CONFIGS = {                                                               # the slices that are ON: d = 2d, a = 2a, b = 2b
    "off": OFF,
    "d": {"FIRMIANA_NO_REUSE_TREES": "1", "FIRMIANA_BORROW_REUSE": "0"},
    "a": {"FIRMIANA_NO_VOLATILE_LOADS": "1", "FIRMIANA_BORROW_REUSE": "0"},
    "da": {"FIRMIANA_BORROW_REUSE": "0"},
    "ab": {"FIRMIANA_NO_VOLATILE_LOADS": "1"},
    "all": {},
}
MORPHIC = ["cfold", "deriv", "rbtree", "rbtree_ck", "nqueens_functional", "nqueens_iterative", "primes_sieve", "text_stats", "calc",
           "parse_json", "words_trie", "unify", "lisp"]
OTHER = {"binary-trees": ("bench/clbg", "binary-trees", ["18"]), "n-body": ("bench/clbg", "n-body", ["5000000"]),
         "dict-insert": ("bench/reuse2", "dict-insert", []), "dict-remove": ("bench/reuse2", "dict-remove", []),
         "set-window": ("bench/reuse2", "set-window", [])}


def morphic_stdin(name, path):
    reps, extra, _, _, _ = morphic.CASES[name]
    if extra is None:
        extra = b""
        samples = os.path.join(morphic.WORK, "bench", "ref", "morphic", "src", "samples", "sample-input")
        for part in morphic.INPUT_FILES[name]:
            with open(os.path.join(samples, part), "rb") as f:
                extra += f.read() + (b"" if name in morphic.AS_IS else b"\n")
    else:
        extra = extra.encode()
    with open(path, "wb") as f:
        f.write(b"%d\n" % reps + extra)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--work", required=True)
    ap.add_argument("--only"); ap.add_argument("--rounds", type=int, default=5); ap.add_argument("--configs", default="off,d,da,all")
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    configs = a.configs.split(",")
    names = a.only.split(",") if a.only else MORPHIC + list(OTHER)
    bad = 0
    for name in names:
        group, sub, args = OTHER.get(name, ("bench/morphic", name, []))
        stdin = os.path.join(work, name + ".stdin")
        if name in OTHER: open(stdin, "wb").close()
        else: morphic_stdin(name, stdin)
        exes = {}
        for cfg in configs:
            root = os.path.join(work, cfg, group.replace("/", "_"))
            if not os.path.isdir(os.path.join(root, sub)):
                os.makedirs(root, exist_ok=True)
                shutil.copytree(os.path.join(REPO, group, sub), os.path.join(root, sub), ignore=shutil.ignore_patterns("elm-stuff"))
                if os.path.isdir(os.path.join(REPO, group, "common")) and not os.path.isdir(os.path.join(root, "common")):
                    shutil.copytree(os.path.join(REPO, group, "common"), os.path.join(root, "common"), ignore=shutil.ignore_patterns("elm-stuff"))
            exe = os.path.join(work, "%s-%s" % (name, cfg))
            env = dict(os.environ); [env.pop(k, None) for k in OFF]; env.update(CONFIGS[cfg])
            p = subprocess.run([a.compiler, "make", "src/Main.fmn", "--optimize", "--output=" + exe], cwd=os.path.join(root, sub), env=env,
                               capture_output=True, text=True)
            if p.returncode:
                print("%-19s %-4s COMPILE FAILED %s" % (name, cfg, (p.stdout + p.stderr)[-600:])); bad += 1; continue
            exes[cfg] = exe
        best = {}; outs = {}
        for _ in range(a.rounds):
            for cfg, exe in exes.items():
                stat = os.path.join(work, "perf.txt")
                with open(stdin, "rb") as i:
                    p = subprocess.run(["perf", "stat", "-x,", "-e", "cycles:u,instructions:u", "-o", stat, exe] + args, stdin=i, capture_output=True)
                vals = {}
                for line in open(stat):
                    f = line.split(",")
                    if len(f) > 2 and f[0].isdigit(): vals[f[2].split(":")[0]] = int(f[0])
                if p.returncode or "cycles" not in vals:
                    print("%-19s %-4s RUN FAILED exit %d %s" % (name, cfg, p.returncode, p.stderr[-200:])); bad += 1; continue
                outs.setdefault(cfg, p.stdout)
                if outs[cfg] != p.stdout: print("%-19s %-4s OUTPUT CHANGES between runs" % (name, cfg)); bad += 1
                c, n = best.get(cfg, (vals["cycles"], vals["instructions"]))
                best[cfg] = (min(c, vals["cycles"]), min(n, vals["instructions"]))
        expected = os.path.join(REPO, group, sub, "expected.txt")
        want = open(expected, "rb").read() if os.path.isfile(expected) else None
        base = configs[0]
        for cfg in configs:
            if cfg not in best: continue
            c, n = best[cfg]
            note = hashlib.md5(outs[cfg]).hexdigest()[:8]
            if base in outs and outs[cfg] != outs[base]: note += " DIFFERS from " + base; bad += 1
            if want is not None and outs[cfg] != want: note += " NOT expected.txt"; bad += 1
            rel = ""
            if base in best and cfg != base:
                rel = "  %+6.1f%% c %+6.1f%% i" % ((c - best[base][0]) * 100.0 / best[base][0], (n - best[base][1]) * 100.0 / best[base][1])
            print("%-19s %-4s %8.3f Gc %8.3f Gi%s  %s" % (name, cfg, c / 1e9, n / 1e9, rel, note), flush=True)
    print("measure: %d problems" % bad)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
