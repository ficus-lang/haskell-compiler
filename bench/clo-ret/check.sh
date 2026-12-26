#!/bin/bash
# check.sh OUTDIR: CR-1 on the two state-function programs (state, record) and on bench/notes/repro/closure-maybe.
#   NEW (default bin/elmficCR1) against BASE (default bin/elmficH20e8e885, ficus 20e8e885):
#   - with FIRMIANA_NO_CLORET=1 the program text of NEW equals that of BASE byte for byte (the runtime text is cut out,
#     firmiana-tests/runtime_cut.py: fmn_code in fmn_rt.h has the CR-1 fields);
#   - gcc and clang -Wall -Wextra -pedantic without a warning, gcc ASan+UBSan with 0 live objects, --no-rc C;
#   - the output of every build equals BASE's.
# Run it inside one memory-capped scope:
#   systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 900 bash bench/clo-ret/check.sh DIR
here=$(cd "$(dirname "$0")" && pwd); W=$(cd "$here/../../.." && pwd); R=$(cd "$here/../.." && pwd)
out=$(mkdir -p "$1" && cd "$1" && pwd)
NEW=${NEW:-$W/bin/elmficCR1}; BASE=${BASE:-$W/bin/elmficH20e8e885}
unset FIRMIANA_HOME
mkdir -p "$out/home"; [ -d "$out/home/0.19.3" ] || cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$out/home/"
export ELM_HOME=$out/home
fails=0
say() { echo "$*"; case $1 in FAIL*) fails=$((fails + 1));; esac; }
W2="-std=c99 -pedantic -Wall -Wextra -Wno-unused-function -ffp-contract=off"
for p in state record closure-maybe; do
  src=$here/$p; [ $p = closure-maybe ] && src=$W/bench/notes/repro/closure-maybe
  d=$out/$p; rm -rf "$d"; mkdir -p "$d"; cp -r "$src/elm.json" "$src/src" "$d/"
  make() { (cd "$d" && env $4 "$1" make src/Main.fmn $3 --output="$2" > "$d/make.log" 2>&1) || { say "FAIL $p: make $2"; tail -20 "$d/make.log"; }; }
  make "$BASE" base.c --optimize FIRMIANA_X=
  make "$NEW" off.c --optimize FIRMIANA_NO_CLORET=1
  make "$NEW" new.c --optimize FIRMIANA_X=
  make "$NEW" norc.c "--optimize --no-rc" FIRMIANA_X=
  make "$BASE" basenorc.c "--optimize --no-rc" FIRMIANA_X=
  same() { python3 "$R/firmiana-tests/runtime_cut.py" cut "$d/$1" "$d/$1.prog" > /dev/null && python3 "$R/firmiana-tests/runtime_cut.py" cut "$d/$2" "$d/$2.prog" > /dev/null && cmp -s "$d/$1.prog" "$d/$2.prog"; }
  same base.c off.c && say "ok   $p: switch off = base program text" || say "FAIL $p: switch off differs from base program text"
  say "     $p: tested calls $(grep -c -- '->rsig == ' "$d/new.c"), typed entries $(grep -Ec '^static fmn_s_[A-Za-z]+ entry[0-9_a-z]*r\(fmn_ref self' "$d/new.c"), own entries typed $(grep -c -- '->ownr != 0' "$d/new.c")"
  if [ "$(grep -c -- '->rsig == ' "$d/new.c")" = 0 ]; then
    same base.c new.c && say "ok   $p: nothing to type, program text = base" || say "FAIL $p: nothing to type, but the program text differs"
  fi
  # small size for the checks
  n=20000
  gcc -std=c99 -ffp-contract=off -O2 "$d/base.c" -o "$d/base" -lm || say "FAIL $p: base build"
  want=$("$d/base" $n)
  for cc in gcc clang; do
    $cc $W2 -O2 "$d/new.c" -o "$d/$cc" -lm 2> "$d/$cc.warn" || say "FAIL $p: $cc build"
    [ -s "$d/$cc.warn" ] && { say "FAIL $p: $cc warnings"; head -5 "$d/$cc.warn"; }
    got=$("$d/$cc" $n); [ "$got" = "$want" ] && say "ok   $p: $cc output $got" || say "FAIL $p: $cc output '$got' want '$want'"
  done
  gcc $W2 -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all -DFMN_NO_POOL -DFMN_STATS -DFMN_DROP_ALL "$d/new.c" -o "$d/san" -lm 2> "$d/san.warn" || { say "FAIL $p: ASan build"; head -5 "$d/san.warn"; }
  got=$("$d/san" $n 2> "$d/san.err"); rc=$?
  [ $rc = 0 ] && [ "$got" = "$want" ] && say "ok   $p: ASan+UBSan, $(grep -i 'live' "$d/san.err" | head -1)" || { say "FAIL $p: ASan+UBSan rc=$rc out '$got'"; head -20 "$d/san.err"; }
  gcc $W2 -O1 "$d/norc.c" -o "$d/norc" -lm 2> "$d/norc.warn" || say "FAIL $p: --no-rc build"
  # the warnings of the base C (fmn_sched.h without counts) are not this slice's
  gcc $W2 -O1 "$d/basenorc.c" -o "$d/basenorc" -lm 2> "$d/basenorc.warn"
  [ "$(grep -c 'warning:' "$d/norc.warn")" -le "$(grep -c 'warning:' "$d/basenorc.warn")" ] || { say "FAIL $p: --no-rc warnings"; head -5 "$d/norc.warn"; }
  got=$("$d/norc" $n); [ "$got" = "$want" ] && say "ok   $p: --no-rc" || say "FAIL $p: --no-rc output '$got' want '$want'"
done
echo "check: $fails failures"
[ $fails = 0 ]
