#!/bin/bash
# VEC-REC: build.sh DIR: generated C, hand edits and programs in DIR; gcc and clang side by side (two compiles at a time).
# Then: measure.py DIR 5 nbody:o,w,k,wk units:o,k,ab,abk riv:o,w,wk inner:o,t. Run both under systemd-run (memory cap) and timeout.
set -e
here=$(cd "$(dirname "$0")" && pwd); tree=$(cd "$here/../.." && pwd); work=$(cd "$tree/.." && pwd)
bin=${BIN:-$work/bin/elmficINTEG37e}; out=$1; mkdir -p "$out/src"
gen() { rm -rf "$out/src/$1"; mkdir -p "$out/src/$1"; cp -r "$2/elm.json" "$2/src" "$out/src/$1/"; [ -z "$3" ] || cp "$3" "$out/src/$1/src/"
  [ ! -f "$out/src/$1/src/Main.fic" ] || mv "$out/src/$1/src/Main.fic" "$out/src/$1/src/Main.fmn"
  sed -i 's/"src", "..\/common\/src"/"src"/' "$out/src/$1/elm.json"
  (cd "$out/src/$1" && "$bin" make src/Main.fmn --output="$out/$1-o.c" > "$out/$1.log"); }
gen nbody "$tree/bench/clbg/n-body" "$tree/bench/clbg/common/src/Bench.fmn"
gen riv "$work/bench/notes/repro/record-in-vector"
gen units "$here/units"
gen inner "$here/inner"
LIST="nbody-w nbody-k nbody-wk nbody-a nbody-b nbody-ab nbody-abc riv-w riv-wk units-k units-br units-ab units-abk units-t inner-t"
for x in $LIST; do python3 "$here/hand.py" "${x%-*}" "${x#*-}" "$out/${x%-*}-o.c" "$out/$x.c"; done
build() { for x in nbody-o riv-o units-o inner-o $LIST; do "$1" -std=c99 -ffp-contract=off -O2 -w "$out/$x.c" -o "$out/$x.$2" -lm -lpthread || return 1; done; }
build gcc gcc & a=$!; build "${CLANG:-/usr/bin/clang}" clang & b=$!
wait $a; wait $b
