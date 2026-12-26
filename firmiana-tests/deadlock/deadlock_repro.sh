#!/bin/sh
# CACHE-2 (fixed by DEADLOCK-1: strict Reporting.Result state; the gate is firmiana-tests/deadlock/run.sh). "thread blocked indefinitely in an MVar operation" when a package is built from source while
# its dependencies come from artifact files: carwow/elm-review-rules, then marcodaniels/elm-robots-humans (which adds
# elm-explorations/test) in one package cache. About 1 run in 4 on a 3 Dec 2026 machine; none with +RTS -N1. Also in fmn
# bcf4af18 and 1c3044df; elm 0.19.3 does not fail.   usage: deadlock_repro.sh /abs/compiler [runs]
set -u
W=$(cd "$(dirname "$0")/../../.." && pwd); S=$(mktemp -d "${TMPDIR:-/tmp}/deadlock.XXXXXX"); trap 'rm -rf "$S"' EXIT
mkdir "$S/h0"; cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$S/h0/"; find "$S/h0" -name 'artifacts*.dat' -delete
bad=0; n=${2:-40}
for i in $(seq "$n"); do
  rm -rf "$S/h" "$S/p"; mkdir "$S/p"; cp -r --reflink=auto "$S/h0" "$S/h"
  for p in carwow/elm-review-rules marcodaniels/elm-robots-humans; do
    d=$S/p/$(basename $p); cp -r "$W/corpus/pkgs-sample/$p" "$d"; rm -rf "$d/elm-stuff"
    (cd "$d" && ELM_HOME=$S/h FIRMIANA_HOME=$S/h timeout 60 "$1" make --report=json > "$S/out" 2>&1) || { bad=$((bad+1)); echo "run $i $p: $(grep -m1 -o 'MVar operation' "$S/out")"; }
  done
done
echo "deadlock_repro: $bad failures in $n runs"
