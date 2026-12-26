#!/bin/sh
# job.sh -- SIEVE-STATE, the timing part (docs/notes/SIEVE-STATE.md). Queued as `run:bench/sieve-state/job.sh`, which
# nq/run.sh starts under the exclusive gate lock. Results: the workspace's results/sieve-state/ (summary.txt).
#   DRY=1 sh bench/sieve-state/job.sh   small limits, one round, no wait for a quiet machine, results in $S/results
# Every step of the note at 1e10 and 1e11, one thread and eight, against primesieve 13.0: the C ceiling at each step,
# the Firmiana page sieve before (countsplit -s) and with kept state (-k), and the same with the C kernels put in (kk).
set -u
HERE=$(cd "$(dirname "$0")" && pwd); R=$(cd "$HERE/../.." && pwd); W=$(dirname "$R"); P=$W/bench/ref/primes/bin
export CLAUDE_CODE_TMPDIR=/home/gordon/claude-tmp
S=${S:-$(mktemp -d /home/gordon/claude-tmp/sieve-state.XXXXXX)}; mkdir -p "$S"
if [ -n "${DRY:-}" ]; then O=$S/results; ROUNDS=1
  C1=100000000; CN1=5761455; C2=1000000000; CN2=50847534
else O=$W/results/sieve-state; ROUNDS=3
  C1=10000000000; CN1=455052511; C2=100000000000; CN2=4118054813
fi
mkdir -p "$O"; SUM=$O/summary.txt; : > "$SUM"; BAD=0
say() { echo "$*" | tee -a "$SUM"; }
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 900"
say "SIEVE-STATE $(date '+%F %T') commit $(git -C "$R" rev-parse --short=8 HEAD) paranoid $(cat /proc/sys/kernel/perf_event_paranoid)"

# ---- the programs: the ceiling as `fmn make` compiles C, countsplit, and countsplit with the C kernels ----
GCC="gcc -std=c99 -O2 -g -mpopcnt -ffp-contract=off"
$CAP $GCC "$HERE/ceiling.c" -o "$S/ceil" -lpthread || { say "FAIL build ceiling"; exit 1; }
sh "$HERE/../mt/build.sh" "$S" || { say "FAIL build countsplit"; exit 1; }
python3 "$HERE/kernels.py" "$S/countsplit.c" "$S/kk.c" && $CAP $GCC "$S/kk.c" -o "$S/kk" -lm -lpthread \
  || { say "FAIL build kk"; exit 1; }
if [ -z "${DRY:-}" ]; then
  git -C "$R" show 1a94e43f:bench/harness/quiet.sh > "$S/quiet.sh"
  sh "$S/quiet.sh" --wait 1800 --logs "$W/ficcus-haskell-compiler/nq/logs/sieve-state" || { say "SKIPPED-noisy"; exit 0; }
fi

EV=instructions:u,cycles:u,task-clock,branch-misses:u
# run NAME EXPECT CMD...: one counted run, pinned to cores 0-7; a line "NAME wall_s cpu_s Ginstr Gcycles GHz IPC Mbrmiss"
run() {
  n=$1; want=$2; shift 2
  $CAP /usr/bin/time -o "$S/tm" -f '%e' perf stat -x, -e $EV -o "$S/st" taskset -c 0-7 "$@" > "$S/out" 2> "$S/err"
  got=$(head -1 "$S/out")
  [ "$got" = "$want" ] || { say "FAIL $n: count '$got', not $want"; BAD=1; return; }
  tail -1 "$S/tm" | cat - "$S/st" | awk -v n="$n" 'NR == 1 { wall = $1; next } { split($0, f, ","); e = f[3]; v = f[1]
    if (e ~ /^instructions/) i = v; else if (e ~ /^cycles/) c = v; else if (e ~ /^task-clock/) t = v
    else if (e ~ /^branch/) b = v }
    END { if (t > 1e6) t /= 1e6; printf "%-24s %7.3f %7.3f %7.2f %7.2f %5.2f %5.2f %7.1f\n", n, wall, t/1e3, i/1e9, c/1e9, c/t/1e6, i/c, b/1e6 }' | tee -a "$SUM"
}
say "name                      wall_s   cpu_s  Ginstr Gcycles   GHz   IPC  Mbrmis   load $(cut -d' ' -f1 /proc/loadavg)"
r=1
while [ $r -le $ROUNDS ]; do
  for m in "lo $CN1 $C1" "hi $CN2 $C2"; do
    set -- $m; k=$1; want=$2; x=$3
    run "$k-primesieve-1" "$want" "$P/primesieve-v13.0" "$x" -c1 -q -t1
    run "$k-ceil-0-firmiana" "$want" "$S/ceil" -k 0 -s 0 -P 17 "$x"           # the Firmiana algorithm in C
    run "$k-ceil-1-kept" "$want" "$S/ceil" -k 0 -s 1 -P 17 "$x"            # + kept state
    run "$k-ceil-2-kernels" "$want" "$S/ceil" -k 1 -s 1 -c 32768 -P 17 "$x"   # + L1 chunks, 64 kernels
    run "$k-ceil-3-pat83" "$want" "$S/ceil" -k 1 -s 1 -c 32768 -P 83 "$x"     # + pattern to 83
    run "$k-ceil-4-aligned" "$want" "$S/ceil" -a 1 -c 32768 -g 262144 "$x"    # + aligned tiers, one pass fill
    run "$k-ceil-4-aligned-512" "$want" "$S/ceil" -a 1 -c 32768 -g 524288 "$x"
    run "$k-firmiana-s-1" "$want" env FMN_WORKERS=0 "$S/countsplit" -s "$x"      # Firmiana before
    run "$k-firmiana-k-1" "$want" env FMN_WORKERS=0 "$S/countsplit" -k 524288 "$x"   # Firmiana, kept state
    run "$k-firmiana-kk-1" "$want" env FMN_WORKERS=0 "$S/kk" -k 524288 "$x"      # same, C kernels
    run "$k-primesieve-8" "$want" "$P/primesieve-v13.0" "$x" -c1 -q -t8
    run "$k-ceil-4-aligned-8" "$want" "$S/ceil" -a 1 -c 32768 -g 524288 -t 8 "$x"
    run "$k-firmiana-s-8" "$want" env FMN_WORKERS=8 "$S/countsplit" -s "$x"
    run "$k-firmiana-k-8" "$want" env FMN_WORKERS=8 "$S/countsplit" -k 524288 "$x"
    run "$k-firmiana-kk-8" "$want" env FMN_WORKERS=8 "$S/kk" -k 524288 "$x"
  done
  r=$((r + 1))
done
say "done $(date '+%F %T'), BAD=$BAD; scratch $S"
[ "$BAD" = 0 ]
