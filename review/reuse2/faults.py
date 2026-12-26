#!/usr/bin/env python3
"""REUSE2-REV: the fault kinds of FIRMIANA_RC_MUTATE on one program, compile only: every mutant must be refused by RcCheck.
  faults.py SRC.fmn [--prefixes n,r,s,] [--sample 1.0]   ("" = any dup or drop removed)
A mutant that is accepted is kept as miss_<prefix><K>.c for a run under the sanitizers."""
import argparse, os, random, shutil, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rev

END = ("there is no dup or drop number", "there is no reset or reuse number", "there is no S6 site number", "there is no split fault number", "there is no kept field fault number", "there is no late arm fault number", "there is no passed token fault number",
       "there is no view root number", "there is no lent view number", "there is no unpack swap number", "there is no tree fault number", "there is no field index fault number")


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("src"); ap.add_argument("--prefixes", default="n,r,s,v,u,d,"); ap.add_argument("--sample", type=float, default=1.0)
    ap.add_argument("--elm", default=os.path.join(rev.W, "bin", "elmficREUSE2a")); ap.add_argument("--mt", action="store_true")
    a = ap.parse_args()
    mod = os.path.splitext(os.path.basename(a.src))[0]
    work = os.path.join(rev.S, "f_" + mod); shutil.rmtree(work, ignore_errors=True); os.makedirs(os.path.join(work, "src"))
    shutil.copy(a.src, os.path.join(work, "src")); open(os.path.join(work, "elm.json"), "w").write(rev.ELM_JSON)
    env0 = dict(os.environ, ELM_HOME=os.path.join(rev.S, "home")); env0.pop("FIRMIANA_HOME", None)
    rng = random.Random(1); total = missed = 0
    for prefix in a.prefixes.split(","):
        n = caught = 0; k = 0
        while True:
            take = prefix != "" or a.sample >= 1.0 or rng.random() < a.sample or k % 400 == 0
            if take:
                p = subprocess.run([a.elm, "make", "src/" + mod + ".fmn", "--output=x.c", "--rc"], cwd=work, env=dict(env0, FIRMIANA_RC_MUTATE=prefix + str(k)), capture_output=True, text=True)
                text = p.stdout + p.stderr
                if any(t in text for t in END): break
                n += 1
                if p.returncode != 0 and "rc check:" in text: caught += 1
                else:
                    missed += 1; print("MISSED %s%d (exit %d) %s" % (prefix, k, p.returncode, text[-200:]))
                    if p.returncode == 0: shutil.copy(os.path.join(work, "x.c"), os.path.join(work, "miss_%s%d.c" % (prefix, k)))
            k += 1
        total += n
        print("%s prefix '%s': %d mutants, %d refused (sites 0..%d)" % (mod, prefix, n, caught, k - 1), flush=True)
    print("%s %s: %d mutants, %d missed" % ("ok  " if missed == 0 else "BAD ", mod, total, missed))
    return 1 if missed else 0


if __name__ == "__main__":
    sys.exit(main())
