#!/usr/bin/env python3
"""check.py [--size small|official] [--only a,b] [--ref DIR] [--build DIR]

Build each port with bin/elmficHead and compare its output byte for byte with the reference:
`small` with the Benchmarks Game's own sample outputs (DIR/_download/x), `official` with the outputs
of the reference C at the measured sizes (DIR/out, written by DIR/build-ref.sh). No timing.
Every program runs under a memory cap and a time limit.
"""
import argparse, filecmp, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout"]

# name: (small argument, small stdin, sample output), (official argument, stdin in out/)
CASES = {
    "binary-trees": (("10", None, "binarytrees/10_out"), ("21", None)),
    "fannkuch-redux": (("7", None, "fannkuchredux/7_out"), ("12", None)),
    "n-body": (("1000", None, "nbody/1000_out"), ("50000000", None)),
    "spectral-norm": (("100", None, "spectralnorm/100_out"), ("5500", None)),
    "mandelbrot": (("200", None, "mandelbrot/200_out"), ("16000", None)),
    "fasta": (("1000", None, "fasta/1000_out"), ("25000000", None)),
    "k-nucleotide": ((None, "knucleotide/knucleotide-input1000.txt", "knucleotide/1000_out"), (None, "fasta.txt")),
    "reverse-complement": ((None, "revcomp/revcomp-input1000.txt", "revcomp/1000_out"), (None, "fasta-100000001.txt")),
    "regex-redux": ((None, "regexredux/regexredux-input1000.txt", "regexredux/1000_out"), (None, "fasta-5000000.txt")),
    "pidigits": (("27", None, "pidigits/27_out"), ("10000", None)),
    "pidigits-gmp": (("27", None, "pidigits/27_out"), ("10000", None)),
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--size", default="small", choices=["small", "official"])
    ap.add_argument("--only")
    ap.add_argument("--ref", default=os.path.join(WORK, "bench/ref/clbg"))
    ap.add_argument("--build", default=os.path.join(os.environ.get("TMPDIR", "/var/tmp"), "clbg-build"))
    ap.add_argument("--compiler", default=os.path.join(WORK, "bin/elmficHead"))
    ap.add_argument("--timeout", default="1800")
    a = ap.parse_args()
    os.makedirs(a.build, exist_ok=True)
    if a.size == "official":
        # the inputs beside the programs: --build DIR then serves as --dir of cases.json
        for _, (_, stdin) in CASES.values():
            link = os.path.join(a.build, stdin) if stdin else None
            if link and not os.path.lexists(link):
                os.symlink(os.path.join(a.ref, "out", stdin), link)
    bad = []
    for name in (a.only.split(",") if a.only else CASES):
        exe = os.path.join(a.build, name)
        make = subprocess.run(CAP + ["600", a.compiler, "make", "src/Main.fic", "--output=" + exe, "--optimize"],
                              cwd=os.path.join(HERE, name), capture_output=True, text=True)
        if make.returncode:
            print(name, "BUILD FAILED\n" + make.stdout[-3000:] + make.stderr[-3000:])
            bad.append(name)
            continue
        small, official = CASES[name]
        if a.size == "small":
            arg, stdin, want = small
            stdin = stdin and os.path.join(a.ref, "_download/x", stdin)
            want = os.path.join(a.ref, "_download/x", want)
        else:
            arg, stdin = official
            stdin = stdin and os.path.join(a.ref, "out", stdin)
            want = os.path.join(a.ref, "out", name.replace("-gmp", "") + ".txt")
        got = exe + ".out"
        with open(got, "wb") as out, open(stdin or os.devnull, "rb") as inp:
            run = subprocess.run(CAP + [a.timeout, exe] + ([arg] if arg else []),
                                 stdin=inp, stdout=out, stderr=subprocess.PIPE)
        if run.returncode:
            print(name, "exit", run.returncode, run.stderr.decode(errors="replace")[-600:])
            bad.append(name)
        elif not filecmp.cmp(got, want, shallow=False):
            print(name, "DIFFERS", got, want)
            bad.append(name)
        else:
            print(name, "ok", os.path.getsize(got), "bytes")
        if os.path.exists(got) and name not in bad:
            os.remove(got)
        sys.stdout.flush()
    print("failed:", bad)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
