#!/bin/sh
# job.sh -- PRIME-ALG, the timing part (docs/notes/PRIME-ALG.md). Queued as `run:bench/prime-alg/job.sh`, which nq/run.sh starts
# under the exclusive gate lock. Results: the workspace's results/prime-alg/ (summary.txt and one perf report per run).
#   DRY=1 sh bench/prime-alg/job.sh   small sizes, one round, no wait for a quiet machine, results in $S/results: checks the script
# The levels this measures against, at one thread and at eight: the user's Haskell with GHC's native code generator (the gate),
# the same with the LLVM backend (the target), and primecount (the goal). The Haskell is built in scratch from the user's
# read-only folder; its source is never copied into this repository.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); R=$(cd "$HERE/../.." && pwd); W=$(dirname "$R"); P=$W/bench/ref/primes/bin
HS=${HS:-$(dirname "$W")/arithmoiDevel/arithmoi}
export CLAUDE_CODE_TMPDIR=/home/gordon/claude-tmp
S=${S:-$(mktemp -d /home/gordon/claude-tmp/prime-alg.XXXXXX)}; mkdir -p "$S"
if [ -n "${DRY:-}" ]; then O=$S/results; ROUNDS=1
  G1=10000000000000; GN1=346065536839; G2=100000000000000; GN2=3204941750802
  C1=1000000000; CN1=50847534; C2=10000000000; CN2=455052511
else O=$W/results/prime-alg; ROUNDS=3
  G1=10000000000000000; GN1=279238341033925; G2=100000000000000000; GN2=2623557157654233
  C1=10000000000; CN1=455052511; C2=100000000000; CN2=4118054813
fi
mkdir -p "$O"; SUM=$O/summary.txt; : > "$SUM"; BAD=0
say() { echo "$*" | tee -a "$SUM"; }
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 900"
say "PRIME-ALG $(date '+%F %T') commit $(git -C "$R" rev-parse --short=8 HEAD) paranoid $(cat /proc/sys/kernel/perf_event_paranoid)"

# ---- the programs: ours from this worktree, the Haskell from the user's folder into scratch ----
sh "$HERE/../mt/build.sh" "$S" || { say "FAIL build"; exit 1; }
mkdir -p "$S/hs" "$S/ong" "$S/oll" "$S/oth"
for f in Math/NumberTheory/Primes/Counting/CountingImpl.hs Math/NumberTheory/Primes/Sieve/Sieve.hs \
         Math/NumberTheory/Primes/Sieve/Kernels.hs Math/NumberTheory/Primes/Sieve/WheelIndexing.hs \
         Math/NumberTheory/Primes/Sieve/Eratosthenes.hs; do
  mkdir -p "$S/hs/$(dirname "$f")"; cp "$HS/$f" "$S/hs/$f" || { say "FAIL no $HS/$f"; exit 1; }
done
printf 'import Math.NumberTheory.Primes.Counting.CountingImpl\nimport System.Environment\nmain :: IO ()\nmain = getArgs >>= \\[a] -> print (primeCount (read a))\n' > "$S/hs/Main.hs"
GHC=${GHC:-ghc}
hsbuild() {   # NAME OUTDIR EXTRA...
  n=$1; d=$2; shift 2
  $CAP $GHC -v0 -j1 -O2 -msse4.2 -mbmi -i"$S/hs" -outputdir "$S/$d" -o "$S/$n" "$S/hs/Main.hs" "$@" +RTS -M6g > "$S/$n.log" 2>&1 \
    || { say "SKIP $n (build failed, see $S/$n.log)"; return 1; }
}
hsbuild hs-ncg ong -fasm || true                                    # the gate
hsbuild hs-ncg-t oth -fasm -threaded -rtsopts || true               # the gate, several threads
if [ -x /usr/bin/opt-15 ] && [ -x /usr/bin/llc-15 ]; then           # the target, if LLVM is there
  hsbuild hs-llvm oll -fllvm -pgmlo /usr/bin/opt-15 -pgmlc /usr/bin/llc-15 || true
else say "NOTE no LLVM 15 (opt-15, llc-15): the target build is missing"; fi
if [ -z "${DRY:-}" ]; then
  git -C "$R" show 1a94e43f:bench/harness/quiet.sh > "$S/quiet.sh"
  sh "$S/quiet.sh" --wait 1800 --logs "$W/ficcus-haskell-compiler/nq/logs/prime-alg" || { say "SKIPPED-noisy"; exit 0; }
fi

EV=instructions:u,cycles:u,task-clock,branch-misses:u,ex_div_busy:u
# run NAME EXPECT CMD...: one counted run; a line "NAME wall_s cpu_s Ginstr Gcycles GHz IPC Mbrmiss Gdivbusy"
run() {
  n=$1; want=$2; shift 2
  $CAP /usr/bin/time -o "$S/tm" -f '%e' perf stat -x, -e $EV -o "$S/st" "$@" > "$S/out" 2> "$S/err"
  got=$(head -1 "$S/out")
  [ "$got" = "$want" ] || { say "FAIL $n: count '$got', not $want"; BAD=1; return; }
  tail -1 "$S/tm" | cat - "$S/st" | awk -v n="$n" 'NR == 1 { wall = $1; next } { split($0, f, ","); e = f[3]; v = f[1]
    if (e ~ /^instructions/) i = v; else if (e ~ /^cycles/) c = v; else if (e ~ /^task-clock/) t = v
    else if (e ~ /^branch/) b = v; else if (e ~ /^ex_div/) d = v }
    END { if (t > 1e6) t /= 1e6; printf "%-22s %7.2f %7.2f %7.1f %7.1f %5.2f %5.2f %7.0f %6.1f\n", n, wall, t/1e3, i/1e9, c/1e9, c/t/1e6, i/c, b/1e6, d/1e9 }' | tee -a "$SUM"
}
hsrun() {   # NAME EXPECT BINARY LIMIT [RTS...]
  n=$1; want=$2; b=$3; x=$4; shift 4
  [ -x "$S/$b" ] || { say "SKIP $n (no $b)"; return; }
  run "$n" "$want" "$S/$b" "$x" "$@"
}
say "name                    wall_s   cpu_s  Ginstr Gcycles   GHz   IPC  Mbrmis Gdivbz   load $(cut -d' ' -f1 /proc/loadavg)"
r=1
while [ $r -le $ROUNDS ]; do
  for m in "gourdon-lo $GN1 $G1" "gourdon-hi $GN2 $G2"; do
    set -- $m; k=$1; want=$2; x=$3
    run "$k-1" "$want" env FIC_WORKERS=0 "$S/countsplit" "$x"
    run "$k-8" "$want" env FIC_WORKERS=8 "$S/countsplit" "$x"
    hsrun "$k-hs-ncg" "$want" hs-ncg "$x"                       # gate, one thread
    hsrun "$k-hs-llvm" "$want" hs-llvm "$x"                      # target, one thread
    hsrun "$k-hs-ncg-8" "$want" hs-ncg-t "$x" +RTS -N8 -qg -A64m -RTS
    run "$k-primecount-1" "$want" "$P/primecount-v9.1" "$x" -t1
    run "$k-primecount-8" "$want" "$P/primecount-v9.1" "$x" -t8
    if [ -x /usr/bin/primecount ]; then                          # goal: the distribution's 8.6
      run "$k-primecount86-1" "$want" /usr/bin/primecount "$x" -t1
      run "$k-primecount86-8" "$want" /usr/bin/primecount "$x" -t8
    fi
  done
  for m in "sieve-lo $CN1 $C1" "sieve-hi $CN2 $C2"; do
    set -- $m; k=$1; want=$2; x=$3
    run "$k-1" "$want" env FIC_WORKERS=0 "$S/countsplit" -s "$x"
    run "$k-8" "$want" env FIC_WORKERS=8 "$S/countsplit" -s "$x"
    run "$k-primesieve-1" "$want" "$P/primesieve-v13.0" "$x" -c1 -q -t1
    run "$k-primesieve-8" "$want" "$P/primesieve-v13.0" "$x" -c1 -q -t8
  done
  r=$((r + 1))
done

# where the time goes: one recorded run of each of ours and of the Haskell builds
rec() {
  rn=$1; shift
  $CAP perf record -q -e cycles:u -c 10000000 -o "$S/rec.data" "$@" > /dev/null 2>&1
  { echo "== $rn"; perf report -i "$S/rec.data" --stdio --sort sym 2>/dev/null | grep -v '^#' | grep . | head -16 | cut -c1-110; } > "$O/record-$rn.txt"
}
rec gourdon-1 env FIC_WORKERS=0 "$S/countsplit" "$G1"
rec gourdon-8 env FIC_WORKERS=8 "$S/countsplit" "$G1"
rec sieve-1 env FIC_WORKERS=0 "$S/countsplit" -s "$C1"
for b in hs-ncg hs-llvm; do [ -x "$S/$b" ] && rec "gourdon-$b" "$S/$b" "$G1"; done

say "done $(date '+%F %T'), BAD=$BAD; scratch $S"
[ "$BAD" = 0 ]
