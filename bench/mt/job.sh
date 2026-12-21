#!/bin/sh
# job.sh -- MT-MEASURE, the timing part (docs/notes/MT-MEASURE.md). Queued as `run:bench/mt/job.sh`, which nq/run.sh starts under
# the exclusive gate lock. Results: the workspace's results/mt-measure/ (summary.txt, one perf report and one trace per run).
#   DRY=1 sh bench/mt/job.sh    small sizes, one round, no wait for a quiet machine, results in $S/results: checks the script
# About 12 minutes on a quiet machine: three rounds, since one run of a kind has shown up to 20% of spread.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); R=$(cd "$HERE/../.." && pwd); W=$(dirname "$R"); P=$W/bench/ref/primes/bin
export CLAUDE_CODE_TMPDIR=/home/gordon/claude-tmp
S=${S:-$(mktemp -d /home/gordon/claude-tmp/mt-measure.XXXXXX)}; mkdir -p "$S"
if [ -n "${DRY:-}" ]; then O=$S/results; G=10000000000000; GN=346065536839; C=1000000000; CN=50847534; ROUNDS=1; V=$C; VN=$CN; VG=$G; VGN=$GN
else O=$W/results/mt-measure; G=100000000000000000; GN=2623557157654233; C=100000000000; CN=4118054813; ROUNDS=3
     V=10000000000; VN=455052511; VG=10000000000000000; VGN=279238341033925; fi
mkdir -p "$O"; SUM=$O/summary.txt; : > "$SUM"; BAD=0
say() { echo "$*" | tee -a "$SUM"; }
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 300"
CORES=$(cat /sys/devices/system/cpu/cpu*/topology/thread_siblings_list | sort -u | sed 's/[,-].*//' | sort -n | paste -sd,)   # one CPU of each core
say "MT-MEASURE $(date '+%F %T') commit $(git -C "$R" rev-parse --short=8 HEAD) paranoid $(cat /proc/sys/kernel/perf_event_paranoid) one CPU per core: $CORES"

sh "$HERE/build.sh" "$S" || { say "FAIL build"; exit 1; }
python3 "$HERE/variants.py" "$S/countsplit.c" "$S" || { say "FAIL variants"; exit 1; }
for v in guard byte unroll8 nochk; do
  $CAP gcc -std=c99 -O2 -mpopcnt -ffp-contract=off "$S/v-$v.c" -o "$S/v-$v" -lm -lpthread || { say "FAIL gcc $v"; exit 1; }
done
if [ -z "${DRY:-}" ]; then
  git -C "$R" show 1a94e43f:bench/harness/quiet.sh > "$S/quiet.sh"      # BENCH-T's (branch bench/set)
  sh "$S/quiet.sh" --wait 1800 --logs "$W/ficcus-haskell-compiler/nq/logs/mt-measure" || { say "SKIPPED-noisy"; exit 0; }
fi

EV=instructions:u,cycles:u,task-clock,page-faults,branch-misses:u,l2_cache_req_stat.ic_dc_miss_in_l2:u,ex_div_busy:u
# run NAME EXPECT CMD...: one counted run; a line "NAME wall_s cpu_s Ginstr Gcycles GHz IPC Mbrmiss Ml2miss Gdivbusy voluntary involuntary switches"
run() {
  n=$1; want=$2; shift 2
  $CAP /usr/bin/time -o "$S/tm" -f '%e %w %c' perf stat -x, -e $EV -o "$S/st" "$@" > "$S/out" 2> "$S/err"
  got=$(head -1 "$S/out")
  [ "$got" = "$want" ] || { say "FAIL $n: count '$got', not $want"; BAD=1; return; }
  tail -1 "$S/tm" | cat - "$S/st" | awk -v n="$n" 'NR == 1 { wall = $1; vs = $2; is = $3; next } { split($0, f, ","); e = f[3]; v = f[1]
    if (e ~ /^instructions/) i = v; else if (e ~ /^cycles/) c = v; else if (e ~ /^task-clock/) t = v; else if (e ~ /^branch/) b = v
    else if (e ~ /^l2_/) l = v; else if (e ~ /^ex_div/) d = v }
    END { if (t > 1e6) t /= 1e6; printf "%-24s %7.2f %7.2f %7.1f %7.1f %5.2f %5.2f %7.0f %7.0f %6.1f %8d %6d\n", n, wall, t/1e3, i/1e9, c/1e9, c/t/1e6, i/c, b/1e6, l/1e6, d/1e9, vs, is }' | tee -a "$SUM"
}
say "name                      wall_s   cpu_s  Ginstr Gcycles   GHz   IPC  Mbrmis  Ml2mis Gdivbz   vol.sw inv.sw   load $(cut -d' ' -f1 /proc/loadavg)"
r=1
while [ $r -le $ROUNDS ]; do
  for m in "gourdon $GN $G" "sieve $CN -s $C"; do
    set -- $m; k=$1; want=$2; shift 2
    run $k-1 $want env FIC_WORKERS=1 "$S/countsplit" "$@"
    run $k-8 $want env FIC_WORKERS=8 "$S/countsplit" "$@"
    run $k-8-cores $want taskset -c "$CORES" env FIC_WORKERS=8 "$S/countsplit" "$@"
    run $k-16 $want env FIC_WORKERS=16 "$S/countsplit" "$@"
  done
  for t in 1 8; do
    run primecount-$t $GN "$P/primecount-v9.1" $G -t$t
    run primesieve-$t $CN "$P/primesieve-v13.0" $C -c1 -q -t$t
  done
  for v in countsplit v-guard v-byte v-unroll8; do run $v-sieve-small $VN env FIC_WORKERS=0 "$S/$v" -s $V; done
  for v in countsplit v-nochk v-unroll8; do run $v-gourdon-small $VGN env FIC_WORKERS=0 "$S/$v" $VG; done
  r=$((r + 1))
done

# where the time goes: one recorded run each, by function
rec() {
  rn=$1; shift
  $CAP perf record -q -e cycles:u -c 10000000 -o "$S/rec.data" "$@" > /dev/null 2>&1
  { echo "== $rn"; perf report -i "$S/rec.data" --stdio --sort sym 2>/dev/null | grep -v '^#' | grep . | head -16 | cut -c1-110; } > "$O/record-$rn.txt"
}
for n in 1 8 16; do rec gourdon-$n env FIC_WORKERS=$n "$S/countsplit" $G; rec sieve-$n env FIC_WORKERS=$n "$S/countsplit" -s $C; done
for t in 1 8; do rec primecount-$t "$P/primecount-v9.1" $G -t$t; rec primesieve-$t "$P/primesieve-v13.0" $C -c1 -q -t$t; done

# where the workers wait: the start and end of every piece
for m in "g $G" "s $C"; do
  set -- $m
  for n in 1 8 16; do $CAP env FIC_WORKERS=$n "$S/pagetrace" $1 $2 > "$O/trace-$1$n.txt" || { say "FAIL trace $1 $n"; BAD=1; }; done
  python3 "$HERE/trace.py" "$O/trace-${1}1.txt" 8:"$O/trace-${1}8.txt" 16:"$O/trace-${1}16.txt" > "$O/trace-$1.txt" || { say "FAIL trace.py $1"; BAD=1; }
  cat "$O/trace-$1.txt" >> "$SUM"
done
say "mt-measure: done, failures $BAD, results in $O"
exit $BAD
