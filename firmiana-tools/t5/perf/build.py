#!/usr/bin/env python3
"""build.py --compiler FIRMIANA --t5 EXE --work DIR : PERF-cps. The phase program (phases/PhaseCases.hs with the pilot's ResultCases.hs) by
GHC (DIR/stage/want) and by t5 and FIRMIANA (DIR/project/main.c, main). The list and the interfaces come from a run of presult.py."""
import argparse, glob, os, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(HERE))), "firmiana-tests", "t5")
sys.path.insert(0, TESTS)
import pilots, presult
import run as H

ap = argparse.ArgumentParser()
ap.add_argument("--compiler", required=True); ap.add_argument("--t5", required=True); ap.add_argument("--work", required=True)
a = ap.parse_args()
work = os.path.abspath(a.work)
cases = os.path.join(work, "cases"); os.makedirs(cases, exist_ok=True)
for f in (os.path.join(TESTS, "presult", "ResultCases.hs"), *glob.glob(os.path.join(HERE, "phases", "*.hs"))): shutil.copy(f, cases)
try:
    packages = H.dependencies(work)
    stage = pilots.sources(H, work, cases)
    H.must("ghc", pilots.ghc(packages) + ["compiler/src/Main.hs", "-o", "want", "+RTS", "-M6g", "-RTS"], stage)
    print(pilots.firmiana(H, work, stage, a.t5, os.path.abspath(a.compiler), pilots.environment(work), presult.MAIN.replace("ResultCases", "PhaseCases"), "-O2"))
except H.Failed as e: sys.exit("FAIL %s" % e)
