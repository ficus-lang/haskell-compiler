#!/usr/bin/env python3
"""gaps.py --out DIR --exe DIR [--only a,b] [--runs 3] [--cpu 5] (BENCH-PERF4): the Benchmarks Game programs at reduced sizes, one
thread, against safe Rust and C, in turn; instructions:u, cycles:u and wall time (medians). DIR of --exe holds the Firmiana
programs (check.py --build DIR). Rust that is only in an unsafe version is not in the table; "rust" here has no `unsafe` of its own.
"""
import argparse, os, statistics, time
import measure

BUILD = os.path.join(measure.REF, "clbg", "build")
SAFE = {"fannkuch-redux", "fasta", "n-body", "regex-redux", "reverse-complement", "spectral-norm"}
SIZES = {"binary-trees": ("20", None), "fannkuch-redux": ("11", None), "fasta": ("20000000", None), "k-nucleotide": (None, "fasta:10000000"),
         "mandelbrot": ("7000", None), "n-body": ("25000000", None), "pidigits": ("8000", None),
         "regex-redux": (None, "fasta:2000000"), "reverse-complement": (None, "fasta:40000000"), "spectral-norm": ("5500", None)}


def commands(name, exe):
    arg = SIZES[name][0]
    rust = "rust-safe-target/release/%s-safe" % name if name in SAFE else "rust-target/release/" + name
    ref = [arg] if arg else ["0"]
    c = (["-t", "1"] if name == "fannkuch-redux" else []) + ref
    return {"firmiana": [os.path.join(exe, name)] + ([arg] if arg else []), "rust": [os.path.join(BUILD, rust)] + ref,
            "c": [os.path.join(BUILD, name)] + c}


def main():
    ap = argparse.ArgumentParser(usage=__doc__)
    ap.add_argument("--out", required=True)
    ap.add_argument("--exe", required=True)
    ap.add_argument("--only")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--cpu", type=int, default=5)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    path = os.path.join(a.out, "gaps.json")
    for name in a.only.split(",") if a.only else SIZES:
        got, stdin = {}, measure.stdin_file(SIZES[name][1], a.out)
        cmds = commands(name, a.exe)
        if name == "regex-redux":
            os.environ["RAYON_NUM_THREADS"] = "2"
        for _ in range(a.runs):
            for lang, cmd in cmds.items():
                t = time.monotonic()
                i, c, digest, _ = measure.perf(cmd, stdin, a.cpu)
                got.setdefault(lang, []).append([i, c, digest, time.monotonic() - t])
        med = {l: [statistics.median(r[k] for r in v) for k in (0, 1, 3)] for l, v in got.items()}
        same = len({r[2] for v in got.values() for r in v}) == 1
        print("| %s | %s | %s | %.2f | %.2f | %s |" % (
            name, SIZES[name][0] or SIZES[name][1], " | ".join("%.2f, %.2f, %.2f" % (med[l][0] / 1e9, med[l][1] / 1e9, med[l][2]) for l in med),
            med["firmiana"][1] / med["rust"][1], med["firmiana"][1] / med["c"][1], "same" if same else "OUTPUTS DIFFER"), flush=True)
        all_ = measure.load(path)
        all_[name] = got
        measure.save(path, all_)


if __name__ == "__main__":
    main()
