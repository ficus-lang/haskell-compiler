#!/bin/sh
# build.sh OUT -- MT-MEASURE: every program of the measurement into OUT (the Ficus ones with $ELM, default elmficINTEG26)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); W=$(cd "$HERE/../../.." && pwd); O=$1
ELM=${ELM:-$W/bin/elmficINTEG26}; GHC=${GHC:-ghc-9.10.3}
mkdir -p "$O"
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 900"
ficus() {   # DIR SOURCE NAME
  (cd "$1" && $CAP "$ELM" make "$2" --output="$O/$3.c" > "$O/$3.log" 2>&1) || { tail -40 "$O/$3.log"; exit 1; }
  $CAP gcc -std=c99 -O2 -g -mpopcnt -ffp-contract=off "$O/$3.c" -o "$O/$3" -lm -lpthread
}
ficus "$HERE/../gourdon" src/CountSplit.fic countsplit
ficus "$HERE" src/PageTrace.fic pagetrace
[ -n "${MICRO:-}" ] || exit 0      # the micro benchmarks: not part of the job
mkdir -p "$O/hi1" "$O/hi2"
ficus "$HERE" src/PingPong.fic pingpong
ficus "$HERE" src/SpawnMany.fic spawnmany
$CAP $GHC -v0 -O2 -threaded -rtsopts -outputdir "$O/hi1" "$HERE/hs/PingPong.hs" -o "$O/pingpong-hs" +RTS -M6g
$CAP $GHC -v0 -O2 -threaded -rtsopts -outputdir "$O/hi2" "$HERE/hs/SpawnMany.hs" -o "$O/spawnmany-hs" +RTS -M6g
