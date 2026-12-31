#!/usr/bin/env python3
"""build.py --dir DIR [--only a,b] [--compiler bin/elmficHead] [--ref bench/ref]

Prepare DIR for `bench/harness/run.py --cases bench/morphic/cases.json --dir DIR`: the stdin of each
case (the paper's inputs and repetition counts, bench/ref/morphic `crates/benchmark/src/main.rs`), its
expected output, the Firmiana ports, the Koka programs and the Roc programs (roc.py, BENCH-ROC; also of the case
json-comb in bench/json-comb); then run every program once and compare its
output byte for byte with the Morphic borrow-inference output. No timing. Morphic itself is built by
bench/ref/morphic-build/build-programs.sh, Koka 3.2.9 is in bench/ref/koka/.

    --golden   also write <name>/expected.txt from the Morphic output (and check it against the
               paper repository's samples/expected-output where it has one)
"""
import argparse, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import roc
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout"]

# name: (repetitions, stdin after the repetition line, Firmiana port, Koka program, Koka size argument)
CASES = {
    "cfold": (10, "16\n", True, True, "16"),
    "deriv": (10, "8\n", True, True, "8"),
    "rbtree": (10, "rbtree\n420000", True, True, "420000"),
    "rbtree_ck": (10, "rbtree-ck\n420000", True, True, "420000"),
    "nqueens_functional": (5, "nqueens-functional\n13\n", True, True, "13"),
    "nql": (5, "nqueens-functional\n13\n", True, False, None),
    "nqueens_iterative": (5, "nqueens-iterative\n13\n", True, False, None),
    "primes_sieve": (100, "10000\n", True, False, None),
    "text_stats": (30, None, True, False, None),
    "calc": (200, None, True, False, None),
    "parse_json": (10, None, True, False, None),
    "calc-adapted": (200, None, True, False, None),
    "parse_json-adapted": (10, None, True, False, None),
    "words_trie": (10, None, True, False, None),
    "unify": (1, None, True, False, None),
    "lisp": (30, None, True, False, None),
    "json-comb": (1, None, True, False, None),     # the document of firmiana-tools/gen_json.py (roc.py)
}
NO_MORPHIC = {"json-comb"}
UPSTREAM_EXPECTED = {"primes_sieve": "primes_10000.txt", "calc": "calc_values.txt", "words_trie": "udhr_query_counts.txt",
                     "unify": "unify_solutions.txt"}
# the input files of a case: each but the first two is followed by one more newline, which ends its block
INPUT_FILES = {"text_stats": ["shakespeare.txt"], "calc": ["calc_exprs.txt"], "parse_json": ["citm_catalog.json"],
               "words_trie": ["udhr.txt", "udhr_queries.txt"], "unify": ["unify_problems.txt"],
               "lisp": ["lisp-interpreter.lisp"]}
# a second Firmiana port of a case, compared with the same Morphic programs
VARIANT_OF = {"calc-adapted": "calc", "parse_json-adapted": "parse_json", "nql": "nqueens_functional"}
AS_IS = {"text_stats", "lisp"}
MORPHIC_MODES = ["default", "perceus"]


def run(cmd, cwd=None, stdin=None, stdout=None, limit="900"):
    return subprocess.run(CAP + [limit] + cmd, cwd=cwd, stdin=stdin, stdout=stdout, stderr=subprocess.PIPE)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dir", required=True)
    ap.add_argument("--only")
    ap.add_argument("--golden", action="store_true")
    ap.add_argument("--compiler", default=os.path.join(WORK, "bin", "elmficHead"))
    ap.add_argument("--ref", default=os.path.join(WORK, "bench", "ref"))
    a = ap.parse_args()
    out = os.path.abspath(a.dir)
    os.makedirs(out, exist_ok=True)
    samples = os.path.join(a.ref, "morphic", "src", "samples")
    koka = os.path.join(a.ref, "koka", "v3.2.9", "bin", "koka")
    bad = []
    names = a.only.split(",") if a.only else list(CASES)
    roc_programs, roc_bad = roc.build(names, out)
    bad += roc_bad

    for name in names:
        reps, extra, has_firmiana, has_koka, size = CASES[name]
        base = VARIANT_OF.get(name, name)
        if name == "json-comb":
            extra = roc.json_comb_document(os.path.dirname(os.path.dirname(HERE)))
        elif extra is None:
            extra = b""
            for part in INPUT_FILES[base]:
                with open(os.path.join(samples, "sample-input", part), "rb") as f:
                    extra += f.read() + (b"" if base in AS_IS else b"\n")
        else:
            extra = extra.encode()
        stdin_path = os.path.join(out, name + ".stdin")
        with open(stdin_path, "wb") as f:
            f.write(b"%d\n" % reps + extra)

        programs = dict(roc_programs.get(name, {}))
        for mode in [] if name in NO_MORPHIC else MORPHIC_MODES:
            programs["morphic-" + mode] = [os.path.join(a.ref, "morphic-build", "bin", base + "-" + mode)]
        if has_firmiana:
            exe = os.path.join(out, name + "-firmiana")
            make = run([a.compiler, "make", "src/Main.fmn", "--optimize", "--output=" + exe],
                       cwd=roc.firmiana_dir(name))
            if make.returncode:
                bad.append(name + " fmn build")
                sys.stdout.buffer.write(make.stderr[-4000:])
            else:
                programs["firmiana"] = [exe]
        if has_koka:
            exe = os.path.join(out, name + "-koka")
            # inside the directory: Koka turns "_" in a path into module name parts
            make = run([koka, "-O3", "--cc=gcc", "--stack=256M", "--builddir=" + os.path.join(out, "koka-build", name),
                        "-o", exe, "koka.kk"], cwd=os.path.join(HERE, name), stdout=subprocess.PIPE)
            if make.returncode:
                bad.append(name + " koka build")
                sys.stdout.buffer.write((make.stdout or b"")[-3000:] + make.stderr[-3000:])
            else:
                os.chmod(exe, 0o755)
                programs["koka"] = [exe, str(reps), size]

        expected_path = os.path.join(roc.case_dir(name), "expected.txt")
        outputs = {}
        for label, cmd in programs.items():
            got = os.path.join(out, "%s.%s.out" % (name, label))
            with open(stdin_path, "rb") as i, open(got, "wb") as o:
                p = run(cmd, stdin=i, stdout=o)
            if p.returncode:
                bad.append("%s %s exit %d" % (name, label, p.returncode))
                sys.stdout.buffer.write(p.stderr[-1000:])
                continue
            with open(got, "rb") as f:
                outputs[label] = f.read()

        if a.golden and "morphic-default" in outputs:
            os.makedirs(os.path.dirname(expected_path), exist_ok=True)
            with open(expected_path, "wb") as f:
                f.write(outputs["morphic-default"])
            if base in UPSTREAM_EXPECTED:
                with open(os.path.join(samples, "expected-output", UPSTREAM_EXPECTED[base]), "rb") as f:
                    upstream = f.read()
                    if outputs["morphic-default"] not in (upstream, upstream + b"\n"):
                        bad.append(name + " differs from the paper repository's expected output")
        with open(expected_path, "rb") as f:
            want = f.read()
        with open(os.path.join(out, name + ".expected"), "wb") as f:
            f.write(want)
        for label, got in outputs.items():
            if got != want:
                bad.append("%s %s output differs: %r" % (name, label, got[:100]))
        print(name, "ok" if not any(b.startswith(name + " ") for b in bad) else "FAIL",
              " ".join(sorted(outputs)), "(%d bytes)" % len(want), flush=True)

    for b in bad:
        print("FAIL", b)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
