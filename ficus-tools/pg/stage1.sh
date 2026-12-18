#!/bin/sh
# PG-MEASURE: stage 1 of the self-hosted compiler of this tree (the translated sources, their C, and the native ficus-e1), as
# fixedpoint_gate.py builds it, without stages 2 and 3: the HIE files (-O0, +persistent-types +sequential, a build directory
# of its own), t5, then ficus-tests/t5/e1build.py with FICUS (the Haskell compiler of the same commit).
#   S=/scratch/dir FICUS=/abs/path/to/ficus sh ficus-tools/pg/stage1.sh
# Each heavy step waits until 8 GB are "available" (free -m) and runs under systemd-run (MemoryMax=10G, no swap) and timeout.
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
S=${S:?set S to a scratch directory}
FICUS=${FICUS:?set FICUS to the Haskell compiler of this commit}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
mkdir -p "$S"
wait_mem() {
  while [ "$(free -m | awk '/^Mem:/{print $7}')" -lt 8192 ]; do echo "waiting for 8 GB available ($(date +%T))"; sleep 60; done
}
cd "$ROOT"
sh ficus-tests/stamp.sh 2>/dev/null || true
if [ ! -d "$S/hie" ] || [ -z "$(ls "$S/hie")" ]; then
  wait_mem
  $CAP timeout 3000 cabal -j1 --offline --builddir="$S/hie-dist" build exe:ficus --flags="+persistent-types +sequential" \
    --ghc-options="-O0 -fwrite-ide-info -hiedir=$S/hie +RTS -M6g -RTS" > "$S/hie.log" 2>&1
fi
cd "$ROOT/ficus-tools/t5"
$CAP timeout 3000 cabal build -j1 --offline exe:t5 --ghc-options="+RTS -M6g -RTS" > "$S/t5build.log" 2>&1
T5=$(cabal list-bin --offline -v0 exe:t5)
cd "$ROOT"
wait_mem
python3 ficus-tests/t5/e1build.py --compiler "$FICUS" --t5 "$T5" --hie "$S/hie" --work "$S/stage1"
