#!/bin/sh
# test.sh COUNTPLAN: GG-PLAN counts against the known values and the unsplit version (-u).
# Limits 1e9 to 1e17 at 1, 2, 8 and 16 workers; chunk targets 4 and 64 pieces a worker, and every unit a chunk (-k 1e9 -m 0)
# up to 1e12; fixed pages (-f) and no window (-w 0). Prints one line a run and a last line "passed N failed M".
P=$1
set -- 1000000000:50847534 10000000000:455052511 100000000000:4118054813 1000000000000:37607912018 \
  10000000000000:346065536839 100000000000000:3204941750802 1000000000000000:29844570422669 \
  10000000000000000:279238341033925 100000000000000000:2623557157654233
pass=0; fail=0
check() {   # LIMIT WANT WORKERS ARGS...
  x=$1; want=$2; w=$3; shift 3
  got=$(FMN_WORKERS=$w $P "$@" $x 2>&1)
  if [ "$got" = "$want" ]; then pass=$((pass+1)); r=ok; else fail=$((fail+1)); r="FAIL got $got"; fi
  echo "$x w$w $* : $r"
}
for xw in "$@"; do
  x=${xw%%:*}; want=${xw#*:}
  for w in 1 2 8 16; do
    check $x $want $w
    [ $x -le 1000000000000000 ] && check $x $want $w -k 64
  done
  check $x $want 8 -u
  check $x $want 8 -f
  check $x $want 8 -w 0
  check $x $want 16 -k 16 -m 0
  if [ $x -le 1000000000000 ]; then check $x $want 8 -k 1000000000 -m 0; check $x $want 2 -k 1000000000 -m 0 -f -P 65536; fi
done
echo "passed $pass failed $fail"
