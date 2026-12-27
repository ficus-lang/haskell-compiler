#!/bin/bash
# REV-1: vector copies and allocations of the nine shapes of copies/Copies.fmn (1000 steps each), with the passes and with each switch: a line
# per build, `shape: copies/allocations`. No shape may copy more in the first line than in another. Run it inside one memory-limited scope.
#   copies.sh COMPILER ELM_HOME WORKDIR
set -u; H=$(cd "$(dirname "$0")" && pwd); E=$(realpath "$1"); export ELM_HOME=$(realpath "$2"); mkdir -p "$3/src"; cd "$3" || exit 1; cp "$H/elm.json" .
for v in none NO_CLORET NO_CLOSLOTS NO_UNBOXC NO_INLINEMATCH NO_KNOWN_CAPS NO_KNOWN; do echo -n "$v: "; for k in 1 2 3 4 5 6 7 8 9; do
  sed "s/SHAPE/$k/; s/module Copies/module Cop$k/" "$H/copies/Copies.fmn" > src/Cop$k.fmn
  env FIRMIANA_$v=1 "$E" make src/Cop$k.fmn --rc --output=c.c > c.log 2>&1 && gcc -std=gnu99 -w -ffp-contract=off -DFMN_STATS -O1 c.c -o c.x -lm -lpthread && ./c.x > out 2> err || echo -n "FAILS "
  echo -n "$k: $(grep -o ' vec_copy [0-9]*$' err | tail -1 | tr -dc 0-9)/$(grep -o 'allocs [0-9]*' err | tr -dc 0-9)  "; done; echo; done
