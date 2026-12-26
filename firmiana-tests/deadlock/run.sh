#!/bin/bash
# DEADLOCK-1 gate: package builds with cold caches, several at once, bounded time.  usage: run.sh BIN [ROUNDS] [PAR]
# A trial is the sequence that showed "thread blocked indefinitely in an MVar operation" (about 1 trial in 3 on
# ficus 4642379e .. ecb0a8e9): carwow/elm-review-rules builds its packages from source into an empty cache, then
# marcodaniels/elm-robots-humans in the same cache builds elm-explorations/test from source beside cached
# dependencies, so its leaf modules are the first compiles of the process. Each round runs PAR trials at once,
# each with its own copy of elm-home-difftest/0.19.3 without artifacts; every build has a 120 s limit.
# A trial fails on a non-zero exit, a timeout, or "MVar operation" / "<<loop>>" in the output.
# Expected: "deadlock: ROUNDS*PAR trials, 0 failed" (defaults 6 rounds x 3 = 18 trials, about a minute).
set -u
B=$1; rounds=${2:-6}; par=${3:-3}
W=$(cd "$(dirname "$0")/../../.." && pwd)
S=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/deadlock.XXXXXX"); trap 'rm -rf "$S"' EXIT
mkdir -p "$S/h0"; cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$S/h0/"; find "$S/h0" -name 'artifacts*.dat' -delete

trial() {   # trial DIR : prints "ok" or "FAIL <reason>"
  local t=$1 p d rc
  mkdir -p "$t/p"; cp -r --reflink=auto "$S/h0" "$t/h"
  for p in carwow/elm-review-rules marcodaniels/elm-robots-humans; do
    d=$t/p/$(basename $p); cp -r "$W/corpus/pkgs-sample/$p" "$d"; rm -rf "$d/elm-stuff"
    (cd "$d" && ELM_HOME=$t/h FIRMIANA_HOME=$t/h timeout -k 10 120 "$B" make --report=json > "$t/out" 2>&1); rc=$?
    if [ $rc != 0 ] || grep -q 'MVar operation\|<<loop>>' "$t/out"; then
      echo "FAIL $p exit $rc: $(grep -m1 -o 'MVar operation\|<<loop>>' "$t/out" || head -c 200 "$t/out" | tr '\n' ' ')"; return
    fi
  done
  echo ok
}

n=0; bad=0
for r in $(seq "$rounds"); do
  for j in $(seq "$par"); do trial "$S/r$r-$j" > "$S/r$r-$j.res" & done; wait
  for j in $(seq "$par"); do
    n=$((n+1)); res=$(cat "$S/r$r-$j.res")
    [ "$res" = ok ] || { bad=$((bad+1)); echo "round $r trial $j: $res"; }
    rm -rf "$S/r$r-$j"
  done
done
echo "deadlock: $n trials, $bad failed"
[ $bad = 0 ]
