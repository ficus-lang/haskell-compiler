#!/usr/bin/env python3
"""build.py -- build the BENCH-MT task programs into DIR (BENCH-MT).

  build.py --dir DIR --compiler elmficNN [--only pingpong,spawn] [--haskell-only | --firmiana-only]

DIR/NAME is the Firmiana program, DIR/NAME-hs the Haskell one (GHC -O2 -threaded, -j1). Every step runs under a
memory cap; the Haskell build uses +RTS -M6g.
"""
import argparse, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout"]
PROGRAMS = ["pingpong", "spawn"]


def capped(cmd, limit, cwd=None):
    p = subprocess.run(CAP + [str(limit)] + cmd, cwd=cwd, capture_output=True, text=True, errors="replace")
    if p.returncode:
        raise SystemExit("build.py: %s: exit %d: %s" % (" ".join(cmd[:4]), p.returncode, (p.stdout + p.stderr).strip()[-1500:]))


def build_firmiana(name, compiler, out):
    exe = os.path.join(out, name)
    if not os.path.exists(exe):
        capped([compiler, "make", "src/Main.fmn", "--optimize", "--output=" + exe], 900, os.path.join(HERE, name))


def build_haskell(name, out):
    exe = os.path.join(out, name + "-hs")
    if os.path.exists(exe):
        return
    with tempfile.TemporaryDirectory(dir=out) as obj:
        capped(["ghc", "-O2", "-threaded", "-rtsopts", "-j1", "-outputdir", obj, "-o", exe,
                os.path.join(HERE, name, "Main.hs"), "+RTS", "-M6g", "-RTS"], 900)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", required=True)
    ap.add_argument("--compiler")
    ap.add_argument("--only")
    ap.add_argument("--haskell-only", action="store_true")
    ap.add_argument("--firmiana-only", action="store_true")
    a = ap.parse_args()
    os.makedirs(a.dir, exist_ok=True)
    for name in (a.only.split(",") if a.only else PROGRAMS):
        if not a.haskell_only:
            build_firmiana(name, os.path.abspath(a.compiler), os.path.abspath(a.dir))
        if not a.firmiana_only:
            build_haskell(name, os.path.abspath(a.dir))
    print("build.py: built in " + a.dir)


if __name__ == "__main__":
    sys.exit(main())
