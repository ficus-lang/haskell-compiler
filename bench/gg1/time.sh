#!/bin/sh
# GG1-TIME: nq job gg1-time (step run:bench/gg1/time.sh, exclusive lock; queued after job gg1). Gourdon 1e16 and the sieve 1e10,
# 5 interleaved rounds, median, cycles:u and instructions:u, one thread: Haskell LLVM 15 v2 (the ratios are to it), VEC-LOOP, GG-1.
# Compilers: bin/elmficGG1 and bin/elmficVECLOOP, else the nq builds of jobs gg1 and vecloop. Program: this worktree's bench/gourdon.
set -eu
W=$(cd "$(dirname "$0")/../.." && pwd); D=/home/gordon/Documents/HaskellWork/FiccusDevel
S=/home/gordon/claude-tmp/gg1time; mkdir -p "$S"
pick() { if [ -x "$D/bin/$1" ]; then echo "$D/bin/$1"; elif [ -x "$D/ficcus-haskell-compiler/nq/bin/$2" ]; then echo "$D/ficcus-haskell-compiler/nq/bin/$2"; else echo "gg1-time: no $1 and no nq/bin/$2" >&2; exit 1; fi; }
GG1=$(pick elmficGG1 gg1-elm); VL=$(pick elmficVECLOOP vecloop-elm)
echo "gg1-time: gg1 = $GG1, vecloop = $VL, load $(cut -d' ' -f1-3 /proc/loadavg)"
for t in gg1 vecloop; do
  [ $t = gg1 ] && F=$GG1 || F=$VL
  rm -rf "${S:?}/$t"; mkdir -p "$S/$t"; cp -r "$W/bench/gourdon" "$S/$t/g"; rm -rf "${S:?}/$t/g/elm-stuff"
  ( cd "$S/$t/g" && systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 1800 env ELM_HOME=/home/gordon/claude-tmp/h228/home "$F" make src/CountSplit.fmn --optimize --output="$S/$t/countsplit" > "$S/$t/make.log" 2>&1 ) || { tail -20 "$S/$t/make.log"; exit 1; }
done
systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 3600 sh -c "python3 '$W/bench/gg1/mm.py' 5 g16 hsv2=x vecloop='$S/vecloop/countsplit' gg1='$S/gg1/countsplit' && python3 '$W/bench/gg1/mm.py' 5 s10 hsv2=x vecloop='$S/vecloop/countsplit' gg1='$S/gg1/countsplit'" | tee "$S/time.txt"
echo "gg1-time: done, $S/time.txt"
