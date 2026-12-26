#!/bin/bash
# T5-E1: Unbox (rule 2) and a pattern that takes a record out of a reference slot (`Just r` of `Maybe a`, r a record with a function
# field). elmficSRC2b and elmficHead crash (the record was rebuilt from one leaf and fmn_nul0). --rc and --no-rc, the outputs fixed.
#   BIN=compiler [S=scratch] firmiana-tests/unboxfield/run.sh      prints ok/FAIL lines and `unboxfield: N checks, M failed`
set -u
HERE=$(cd "$(dirname "$0")" && pwd); W=$(cd "$HERE/../../.." && pwd)
B=${BIN:?BIN=compiler}; case $B in /*) ;; */*) B=$(realpath "$B");; *) B=$W/bin/$B;; esac
S=$(mktemp -d "${S:-${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}}/unboxfield.XXXXXX"); trap 'rm -rf "$S"' EXIT
mkdir -p "$S/home"; cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$S/home/"; export ELM_HOME=$S/home; unset FIRMIANA_HOME
cp -r "$HERE/src" "$HERE/elm.json" "$S/"; cd "$S"
CAP="systemd-run --user --scope -q -p MemoryMax=4G -p MemorySwapMax=0 -- timeout 20"
n=0; bad=0
for mode in --rc --no-rc; do
  rm -rf elm-stuff
  if ! "$B" make src/Main.fmn --output=m.c $mode > make.log 2>&1 || ! gcc -O1 -w -ffp-contract=off m.c -o m -lm; then echo "FAIL $mode compile"; n=$((n+1)); bad=$((bad+1)); continue; fi
  for pair in '["make","a","b"]|make:a,b' '["make","--help"]|d makeei' '["init"]|init:' '["x"]|unknown x' '[]|none'; do
    n=$((n+1)); got=$(FMN_FLAGS="${pair%%|*}" $CAP ./m 2>&1)
    if [ "$got" = "${pair#*|}" ]; then echo "ok   $mode ${pair%%|*}"; else echo "FAIL $mode ${pair%%|*}: got [$got] want [${pair#*|}]"; bad=$((bad+1)); fi
  done
done
echo "unboxfield: $n checks, $bad failed"; [ $bad -eq 0 ]
