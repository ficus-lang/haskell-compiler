#!/bin/bash
# elmmode/run.sh NEWELM ELM_HOME WORK : fix/elm-mode. A `.elm` module accepts and rejects what Elm 0.19.3 does; Firmiana-only rules
# hold in `.fmn` modules only. D10 case 2225 (an alias argument that cannot satisfy a constrained parameter, e.g. `A Int` for
# `type alias A appendable = ...`): each .elm case is built to JS with NEWELM and bin/elm0193 (both accept, JS identical); its
# .fmn twin (case name + fmn) must be rejected by NEWELM with BAD TYPE ARGUMENT. Places: top-level annotation (top), let
# annotation (let), argument of a custom type constructor (union). Then the overlay and syntax cases of fix/elm-strict (vector, vector-c,
# member, mixed), mainfree.sh (FIX-main14) and elmselect.sh (Confidenceman02/elm-select, docs.json).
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
fmnrej() { # case: .fmn, NEWELM must reject with BAD TYPE ARGUMENT
  local c=$1 d=$W/$1; n=$((n+1)); rm -rf "$d"; cp -r "$H/$c" "$d"; rm -rf "$d/elm-stuff"
  if build "$NEW" "$d" Main.fmn new.js new.log; then echo "FAIL $c: .fmn accepted"; fail=1
  elif grep -q "BAD TYPE ARGUMENT" "$d/new.log.err" "$d/new.log"; then echo "ok   $c: .fmn rejected, BAD TYPE ARGUMENT"
  else echo "FAIL $c: .fmn rejected with another error"; head -20 "$d/new.log.err"; fail=1; fi
}
for c in top let union; do same $c; fmnrej ${c}fmn; done
# Vector (overlay module): a .elm module importing it gets MODULE NOT FOUND, the same report as elm0193, on JS and (fix/elm-strict)
# on C too; the .fmn twin compiles to C (JS has no Vector yet)
n=$((n+1)); d=$W/vector; rm -rf "$d"; cp -r "$H/vector" "$d"
build "$REF" "$d" Main.elm ref.js ref.log; rv=$?; rm -rf "$d/elm-stuff"; build "$NEW" "$d" Main.elm new.js new.log; nv=$?
if [ $rv -ne 0 ] && [ $nv -ne 0 ] && grep -q "MODULE NOT FOUND" "$d/new.log.err" && cmp -s "$d/ref.log.err" "$d/new.log.err"; then echo "ok   vector: .elm rejected by both, MODULE NOT FOUND, same report"
else echo "FAIL vector: verdict elm0193 $rv, new $nv (or the reports differ)"; head -20 "$d/new.log.err"; fail=1; fi
n=$((n+1)); rm -rf "$d/elm-stuff"; build "$NEW" "$d" Main.elm new.c newc.log; cv=$?
if [ $cv -ne 0 ] && cmp -s "$d/ref.log.err" "$d/newc.log.err"; then echo "ok   vector-c: .elm rejected to C, MODULE NOT FOUND, the report of elm0193"
else echo "FAIL vector-c: exit $cv (or the report differs from elm0193's)"; head -20 "$d/newc.log.err"; fail=1; fi
# fix/elm-strict: Firmiana syntax in a .elm module (a member definition) gets Elm's own error (the report of elm0193) and one hint line
n=$((n+1)); d=$W/member; rm -rf "$d"; cp -r "$H/member" "$d"
build "$REF" "$d" Main.elm ref.js ref.log; rv=$?; rm -rf "$d/elm-stuff"; build "$NEW" "$d" Main.elm new.js new.log; nv=$?
awk 'skip && /^$/ {skip=0; next} {skip=0} /^Hint: This is Firmiana syntax; rename the file to .fmn$/ {skip=1; next} {print}' "$d/new.log.err" > "$d/new.nohint"
if [ $rv -ne 0 ] && [ $nv -ne 0 ] && grep -q "Hint: This is Firmiana syntax; rename the file to .fmn" "$d/new.log.err" && cmp -s "$d/ref.log.err" "$d/new.nohint"; then echo "ok   member: .elm member definition, Elm's report plus the hint"
else echo "FAIL member: verdict elm0193 $rv, new $nv (or not Elm's report plus the hint)"; head -20 "$d/new.log.err"; fail=1; fi
# fix/elm-strict: a .elm module may import a .fmn module of the project (mixed project), to C
n=$((n+1)); d=$W/mixed; rm -rf "$d"; cp -r "$H/mixed" "$d"
if build "$NEW" "$d" Main.elm new.c new.log && [ -s "$d/new.c" ]; then echo "ok   mixed: .elm importing a project .fmn module compiles to C"
else echo "FAIL mixed: rejected"; head -20 "$d/new.log.err"; fail=1; fi
n=$((n+1)); d=$W/vectorfmn; rm -rf "$d"; cp -r "$H/vectorfmn" "$d"
if build "$NEW" "$d" Main.fmn new.c new.log && [ -s "$d/new.c" ]; then echo "ok   vectorfmn: .fmn importing Vector compiles to C"
else echo "FAIL vectorfmn: .fmn rejected"; head -20 "$d/new.log.err"; fail=1; fi
# FIX-main14: unannotated `main` with free type variables, to C and WASM against elm0193
n=$((n+1)); sh "$H/mainfree.sh" "$NEW" "$EH" "$W/mainfree" || fail=1
n=$((n+1)); sh "$H/elmselect.sh" "$NEW" "$EH" "$W/select" || fail=1
echo "elmmode: $n cases, fail=$fail"
exit $fail
