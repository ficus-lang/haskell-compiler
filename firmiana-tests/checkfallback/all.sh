#!/bin/sh
# CHECK-FALLBACK, by hand or as `run:firmiana-tests/checkfallback/all.sh` of nq: every planted fault of every kind (of the faults in the counts
# every 25th) in the programs of rccheck_faults.py and in the cases of the loops: each gives the right program and the line.
# BIN: the compiler (default: the one that this worktree built)
cd "$(dirname "$0")/../.." || exit 1
W=$(cd .. && pwd); BIN=${BIN:-$(cabal list-bin exe:fmn)}
P=$(python3 -c 'import sys; sys.path.insert(0, "firmiana-tests/checkfallback"); import run; print(",".join(run.ALL + run.LOOPS))')
exec systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 14400 \
  python3 firmiana-tests/checkfallback/run.py --elm "$BIN" --elm-home "$W/elm-home-difftest" --only faults,groups --each 0 --step 25 --programs "$P" -j 2
