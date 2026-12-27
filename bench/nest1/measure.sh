#!/bin/bash
# NEST-1: measure.sh BIN OUT: the instructions of the programs of bench/morphic and of n-body, the rules on against off (gcc -O2, one run after
# another, two compiles at a time). About a minute. Run it under systemd-run (memory cap) and timeout. The nested updates: firmiana-tests/nestupd.
set -e
R=$(cd "$(dirname "$0")/../.." && pwd); W=$(dirname "$R"); B=$1; O=$2; IN=$W/bench/ref/morphic/src/samples/sample-input
rm -rf "$O"; mkdir -p "$O/bench"; cp -r "$R/bench/morphic" "$R/bench/clbg" "$O/bench/"
printf '50\n%s\n' "$(cat "$IN/calc_exprs.txt")" > "$O/calc.in"; printf '1\n%s\n' "$(cat "$IN/unify_problems.txt")" > "$O/unify.in"
printf '1\n%s\n' "$(cat "$IN/citm_catalog.json")" > "$O/parse_json.in"; { echo 1; cat "$IN/lisp-interpreter.lisp"; } > "$O/lisp.in"; : > "$O/n-body.in"
dir() { [ "$1" = n-body ] && echo bench/clbg/n-body || echo "bench/morphic/$1"; }
make() { cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$O/home-$1"
  for p in lisp calc unify parse_json n-body; do (cd "$O/$(dir $p)" && env ELM_HOME="$O/home-$1" ${2:+$2} ${3:+$3} "$B" make src/Main.fmn --optimize --output="$O/$p-$1.c" > "$O/$p-$1.log" 2>&1) || { cat "$O/$p-$1.log"; return 1; }; done; }
make off FIRMIANA_NO_NESTREAD=1 FIRMIANA_NO_LETREAD=1; make on
for p in lisp calc unify parse_json n-body; do
  for v in off on; do gcc -std=c99 -ffp-contract=off -O2 -w "$O/$p-$v.c" -o "$O/$p-$v" -lm -lpthread & done; wait
  a=; [ $p = n-body ] && a=500000
  for v in off on; do perf stat -x, -e instructions:u -o "$O/$p-$v.st" "$O/$p-$v" $a < "$O/$p.in" > "$O/$p-$v.out"; done
  cmp "$O/$p-off.out" "$O/$p-on.out"; same=differs; cmp -s "$O/$p-off.c" "$O/$p-on.c" && same=equal
  echo "$p $(awk -F, '/instructions/{printf "%.4f ", $1/1e9}' "$O/$p-off.st" "$O/$p-on.st") C $same"
done | awk '{printf "%-10s off %8.4f  on %8.4f G  %+.3f%%  C %s\n", $1, $2, $3, ($3/$2-1)*100, $5}'
