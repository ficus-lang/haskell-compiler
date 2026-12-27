# time.sh: the cycles of VEC-REC, slices 1 to 3 on against off (nq step run:bench/vec-rec/time.sh; it holds the gate lock). About half an hour.
#   [K=24] [ONLY="n-body units"] [BIN=elmficVECREC] [BASE=elmficCS9] [OUT=DIR] sh bench/vec-rec/time.sh
# The C of each program from BIN (on) and from BASE (off: the compiler before the slices; slice 3 has no switch of its own, and with the
# switches of slices 1 and 2 set, the C of BIN is that of BASE elsewhere); K layouts of each (bench/layouts), 3 rounds, on and off in random
# order in the same rounds; gcc and Fedora's clang. A program whose C is the same is an error. n-body: slice 1; units: slices 1 and 2; inner:
# slice 3; the programs of bench/morphic: slice 2, a few places. Result: a table for each C compiler, and OUT/*.json
K=${K:-24}; ONLY=${ONLY:-n-body units inner lisp calc unify parse_json}
R=$(cd "$(dirname "$0")/../.." && pwd); W=$(dirname "$R")
case ${BIN:=elmficVECREC} in /*) ;; *) BIN=$W/bin/$BIN;; esac
case ${BASE:=elmficCS9} in /*) ;; *) BASE=$W/bin/$BASE;; esac
OUT=${OUT:-/home/gordon/claude-tmp/vecrec-time}; IN=$W/bench/ref/morphic/src/samples/sample-input
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout"
die() { echo "FAIL time.sh: $*"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT/x" || exit 1
cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$OUT/home" || exit 1
unset FIRMIANA_HOME FIRMIANA_NO_RECCOPY FIRMIANA_NO_COLD_STORE FIRMIANA_NO_TAKE; export ELM_HOME="$OUT/home"
echo "start $(date '+%F %T') load $(cut -d' ' -f1-3 /proc/loadavg); $("$BIN" version 2>&1 | head -1); $(gcc --version | head -1); $(/usr/bin/clang --version | head -1)"
for v in on off; do mkdir -p "$OUT/$v/bench"; cp -r "$R/bench/morphic" "$R/bench/clbg" "$R/bench/vec-rec" "$OUT/$v/bench/"; done     # elm-stuff stays out of the worktree
# about a second for each run, or less
input() {
  case $1 in
    calc) echo 50; cat "$IN/calc_exprs.txt"; echo;;
    parse_json) echo 3; cat "$IN/citm_catalog.json"; echo;;
    unify) echo 1; cat "$IN/unify_problems.txt"; echo;;
    lisp) echo 3; cat "$IN/lisp-interpreter.lisp";;
  esac
}
FILES=
for p in $ONLY; do
  d=bench/morphic/$p; a='[]'
  case $p in n-body) d=bench/clbg/$p; a='["3000000"]';; units) d=bench/vec-rec/$p; a='["100000", "100"]';; inner) d=bench/vec-rec/$p; a='["set", "40000"]';; esac
  input "$p" > "$OUT/$p.in"
  for v in on off; do
    b=$BIN; [ $v = off ] && b=$BASE
    (cd "$OUT/$v/$d" && $CAP 300 "$b" make src/Main.fmn --optimize --output="$OUT/$p-$v.c") > "$OUT/$p-$v.log" 2>&1 || die "$p does not compile: $OUT/$p-$v.log"
  done
  cmp -s "$OUT/$p-on.c" "$OUT/$p-off.c" && die "$p: the C is the same with the slices on and off"
  echo "{\"$p\": {\"program\": \"$p\", \"args\": $a, \"stdin\": \"$p.in\"}}" > "$OUT/$p.json"
  FILES="$FILES $p:off=$OUT/$p-off.c $p:on=$OUT/$p-on.c"
done
$CAP 2400 python3 "$R/bench/layouts/build.py" -o "$OUT/x" -k "$K" -j 2 --cc gcc --cc /usr/bin/clang $FILES > "$OUT/build.log" 2>&1 || { tail -5 "$OUT/build.log"; die "build.py"; }
echo "built $(date '+%T') load $(cut -d' ' -f1-3 /proc/loadavg)"
for cc in gcc clang; do
  for p in $ONLY; do
    $CAP 1800 python3 "$R/bench/layouts/bench.py" "$OUT/x" "$OUT/$p.json" off.$cc on.$cc --json "$OUT/$p.$cc.json" > "$OUT/$p.$cc.txt" 2>&1 || { tail -5 "$OUT/$p.$cc.txt"; die "$p $cc"; }
  done
  echo; python3 "$R/bench/vec-rec/table.py" "$OUT" $cc $ONLY || die table.py
done
echo; echo "end $(date '+%F %T') load $(cut -d' ' -f1-3 /proc/loadavg)"
rm -rf "$OUT/x" "$OUT/home" "$OUT/on" "$OUT/off"
