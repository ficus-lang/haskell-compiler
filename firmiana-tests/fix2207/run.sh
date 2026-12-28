#!/bin/bash
# fix2207/run.sh NEWELM ELM_HOME WORK : elm/compiler#2207 (FIX-2207). A module that imports unannotated mutually recursive
# definitions crashed elm 0.19.0-0.19.3 ("unable to find" in Type.Solve.srcTypeToVar): Type.toAnnotation runs on each
# definition of the group in turn, and getVarNames left its marks on the shared type, so the second definition's Forall
# lacked the variables the first had named. Each case is a project whose Main imports the group (module A).
#   compile cases: NEWELM must give the expected verdict (all are valid programs except freshbad) and never crash; the
#   annotations in Main pin the imported types (distinct variables used at distinct types). freshbad must be rejected
#   with the imported type printed as expected (g's own variable named fresh, not a repeat of f's names).
#   elm0193 and elm0194 verdicts are printed for information only: elm0193 crashes on most cases; elm0194 (upstream fix
#   a2d381ea, solver rewrite) crashes on `num` in module A itself, a 0.19.4 regression, so it is not the oracle.
#   run: terminating mutual recursion (two groups, a number variable) built to a native executable by NEWELM; its output
#   must equal elm0193's JS under node for the same program with A annotated (ref/A.elm), which elm0193 compiles.
R=$(cd "$(dirname "$0")/../../.." && pwd); H=$(cd "$(dirname "$0")" && pwd); SP_REPO=$H/../..; . "$H/../safepath.sh"
NEW=$(realpath "$1"); EH=$(realpath "$2"); W=$(realpath -m "$3"); OLD=$R/bin/elm0193; UP=$R/bin/elm0194
CAP=("$H/../capped" --user --scope --quiet -p MemoryMax=4G -p MemorySwapMax=0 timeout -k 5 60)
mkdir -p "$W"; fail=0; n=0
build() { # elm dir out log   (elm.json takes the compiler's own version: elm0194 refuses 0.19.3)
  local ver; ver=$("$1" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | tail -1); [ -n "$ver" ] || ver=0.19.3
  sed -i "s/\"elm-version\": \"[0-9.]*\"/\"elm-version\": \"$ver\"/" "$2/elm.json"
  (cd "$2" && rm -rf elm-stuff && ELM_HOME=$EH "$SAFE" "$1" make src/Main.elm --output="$3" > "$4" 2> "$4.err")
}
verdict() { # rc log
  if grep -qiE "compiler bug|bypassed the normal error|CallStack|srcTypeToVar|Map\.!" "$2" "$2.err"; then echo CRASH
  elif [ "$1" -eq 0 ]; then echo accept; else echo reject; fi
}
compile() { # case expected [line the error text must hold]
  local c=$1 d=$W/$1; n=$((n+1)); rm -rf "$d"; cp -r "$H/$c" "$d"
  build "$OLD" "$d" /dev/null old.log; o=$(verdict $? "$d/old.log")
  build "$UP" "$d" /dev/null up.log; u=$(verdict $? "$d/up.log")
  build "$NEW" "$d" /dev/null new.log; v=$(verdict $? "$d/new.log")
  if [ "$v" != "$2" ]; then echo "FAIL $c: $v, expected $2 (elm0193 $o, elm0194 $u)"; head -15 "$d/new.log.err"; fail=1
  elif [ -n "${3:-}" ] && ! grep -qxF "$3" "$d/new.log.err"; then echo "FAIL $c: error text lacks '$3'"; head -20 "$d/new.log.err"; fail=1
  else echo "ok   $c: $v (elm0193 $o, elm0194 $u)"; fi
}
runcase() {
  local d=$W/run; n=$((n+1)); rm -rf "$d" "$W/runref"; cp -r "$H/run" "$d"; cp -r "$H/run" "$W/runref"; cp "$H/run/ref/A.elm" "$W/runref/src/A.elm"
  local js="const { Elm } = require('./main.js');\nElm.Main.init();\n"
  build "$OLD" "$W/runref" main.js ref.log && printf "$js" > "$W/runref/runner.js" \
    && (cd "$W/runref" && "${CAP[@]}" node runner.js 2>&1 | grep -v "^Compiled in DEV mode" > ref.out) || { echo "FAIL run: elm0193 leg"; fail=1; return; }
  build "$NEW" "$d" prog new.log && (cd "$d" && "${CAP[@]}" ./prog > new.out 2>&1) || { echo "FAIL run: new leg"; head -15 "$d/new.log.err"; fail=1; return; }
  if [ -s "$d/new.out" ] && cmp -s "$W/runref/ref.out" "$d/new.out"; then echo "ok   run: native output equal to elm0193 JS ($(wc -l < "$d/new.out") lines)"
  else echo "FAIL run: output differs"; diff "$W/runref/ref.out" "$d/new.out" | head; fail=1; fi
}
compile fg accept          # upstream repro: f x = g x, g x = f x; Main uses both (g crashed)
compile gonly accept       # only g used
compile rev accept         # other direction: zeta defined first, Map order alpha < zeta
compile fann accept        # f annotated, g not
compile gann accept        # g annotated, f not
compile both accept        # both annotated (control)
compile fresh accept       # g has a variable of its own beside the shared ones
compile freshbad reject "    Int -> List c -> b"
compile num accept         # shared number variable (crashes elm0194 in A)
compile rec3 accept        # three definitions, extensible records and a tuple
compile chain accept       # B uses A's group, Main imports B
compile catalogue accept   # tests/types case 2207-mutual-recursion-exposed as module Rec, with an importer
runcase
echo "fix2207: $n cases, fail=$fail"
exit $fail
