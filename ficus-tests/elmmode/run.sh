#!/bin/bash
# elmmode/run.sh NEWELM ELM_HOME WORK : fix/elm-mode. A `.elm` module accepts and rejects what Elm 0.19.3 does; Ficus-only rules
# hold in `.fic` modules only. D10 case 2225 (an alias argument that cannot satisfy a constrained parameter, e.g. `A Int` for
# `type alias A appendable = ...`): each .elm case is built to JS with NEWELM and bin/elm0193 (both accept, JS identical); its
# .fic twin (case name + fic) must be rejected by NEWELM with BAD TYPE ARGUMENT. Places: top-level annotation (top), let
# annotation (let), argument of a custom type constructor (union). Then elmselect.sh (Confidenceman02/elm-select, docs.json).
R=$(cd "$(dirname "$0")/../../.." && pwd); H=$(cd "$(dirname "$0")" && pwd); SP_REPO=$H/../..; . "$H/../safepath.sh"
NEW=$(realpath "$1"); EH=$(realpath "$2"); W=$(realpath -m "$3"); REF=$R/bin/elm0193
mkdir -p "$W"; fail=0; n=0
build() { # elm dir main out log : stdout to log, stderr (the report) to log.err
  (cd "$2" && ELM_HOME=$EH "$SAFE" "$1" make "src/$3" --output="$4" > "$5" 2> "$5.err")
}
same() { # case: .elm, both accept with identical JS
  local c=$1 d=$W/$1; n=$((n+1)); rm -rf "$d"; cp -r "$H/$c" "$d"; rm -rf "$d/elm-stuff"
  build "$REF" "$d" Main.elm ref.js ref.log; rv=$?; rm -rf "$d/elm-stuff"
  build "$NEW" "$d" Main.elm new.js new.log; nv=$?
  if [ $rv -eq 0 ] && [ $nv -eq 0 ]; then
    if cmp -s "$d/ref.js" "$d/new.js"; then echo "ok   $c: .elm accepted by both, JS identical"; else echo "FAIL $c: JS differs"; fail=1; fi
  else echo "FAIL $c: verdict elm0193 $rv, new $nv"; head -20 "$d/new.log.err"; fail=1; fi
}
ficrej() { # case: .fic, NEWELM must reject with BAD TYPE ARGUMENT
  local c=$1 d=$W/$1; n=$((n+1)); rm -rf "$d"; cp -r "$H/$c" "$d"; rm -rf "$d/elm-stuff"
  if build "$NEW" "$d" Main.fic new.js new.log; then echo "FAIL $c: .fic accepted"; fail=1
  elif grep -q "BAD TYPE ARGUMENT" "$d/new.log.err" "$d/new.log"; then echo "ok   $c: .fic rejected, BAD TYPE ARGUMENT"
  else echo "FAIL $c: .fic rejected with another error"; head -20 "$d/new.log.err"; fail=1; fi
}
for c in top let union; do same $c; ficrej ${c}fic; done
# Vector (overlay module): a .elm module importing it gets MODULE NOT FOUND, the same report as elm0193 (JS build; to C the overlay
# is offered to .elm modules too, a known superset); the .fic twin compiles to C (JS has no Vector yet)
n=$((n+1)); d=$W/vector; rm -rf "$d"; cp -r "$H/vector" "$d"
build "$REF" "$d" Main.elm ref.js ref.log; rv=$?; rm -rf "$d/elm-stuff"; build "$NEW" "$d" Main.elm new.js new.log; nv=$?
if [ $rv -ne 0 ] && [ $nv -ne 0 ] && grep -q "MODULE NOT FOUND" "$d/new.log.err" && cmp -s "$d/ref.log.err" "$d/new.log.err"; then echo "ok   vector: .elm rejected by both, MODULE NOT FOUND, same report"
else echo "FAIL vector: verdict elm0193 $rv, new $nv (or the reports differ)"; head -20 "$d/new.log.err"; fail=1; fi
n=$((n+1)); d=$W/vectorfic; rm -rf "$d"; cp -r "$H/vectorfic" "$d"
if build "$NEW" "$d" Main.fic new.c new.log && [ -s "$d/new.c" ]; then echo "ok   vectorfic: .fic importing Vector compiles to C"
else echo "FAIL vectorfic: .fic rejected"; head -20 "$d/new.log.err"; fail=1; fi
n=$((n+1)); sh "$H/elmselect.sh" "$NEW" "$EH" "$W/select" || fail=1
echo "elmmode: $n cases, fail=$fail"
exit $fail
