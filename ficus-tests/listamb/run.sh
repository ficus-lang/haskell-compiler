#!/bin/bash
# listamb/run.sh NEWELM ELM_HOME WORK : E3 regression (fix/listamb). `List.List` under `import Core as List` (Core exposing a
# type List) must resolve as in Elm 0.19.3. Each .elm case is built to JS with NEWELM and bin/elm0193: same verdict, and the
# same JS (accept) or the same error text (reject). Case e3plainfic (.fic) must be accepted by NEWELM: the E3 addition
# `List.List` itself, which holds in .fic modules only (fix/elm-mode); its .elm twin e3plain is rejected as by elm0193.
R=$(cd "$(dirname "$0")/../../.." && pwd); H=$(cd "$(dirname "$0")" && pwd); SP_REPO=$H/../..; . "$H/../safepath.sh"
NEW=$(realpath "$1"); EH=$(realpath "$2"); W=$(realpath -m "$3"); REF=$R/bin/elm0193
mkdir -p "$W"; fail=0; n=0
build() { # elm dir main out log : stdout to log, stderr (the report) to log.err; compared apart, as the merged order depends on flushing
  (cd "$2" && ELM_HOME=$EH "$SAFE" "$1" make "src/$3" --output="$4" > "$5" 2> "$5.err")
}
same() { # case
  local c=$1 d=$W/$1; n=$((n+1)); rm -rf "$d"; cp -r "$H/$c" "$d"; rm -rf "$d/elm-stuff"
  build "$REF" "$d" Main.elm ref.js ref.log; rv=$?; rm -rf "$d/elm-stuff"
  build "$NEW" "$d" Main.elm new.js new.log; nv=$?
  if [ $rv -eq 0 ] && [ $nv -eq 0 ]; then
    if cmp -s "$d/ref.js" "$d/new.js"; then echo "ok   $c: accepted by both, JS identical"; else echo "FAIL $c: JS differs"; fail=1; fi
  elif [ $rv -ne 0 ] && [ $nv -ne 0 ]; then
    if cmp -s "$d/ref.log" "$d/new.log" && cmp -s "$d/ref.log.err" "$d/new.log.err"; then echo "ok   $c: rejected by both, same error text"; else echo "FAIL $c: error text differs"; diff "$d/ref.log.err" "$d/new.log.err" | head -20; fail=1; fi
  else echo "FAIL $c: verdict elm0193 $rv, new $nv"; head -20 "$d/new.log.err"; fail=1; fi
}
fic() { # case: a .fic case, NEWELM must accept it
  local c=$1 d=$W/$1; n=$((n+1)); rm -rf "$d"; cp -r "$H/$c" "$d"; rm -rf "$d/elm-stuff"
  if build "$NEW" "$d" Main.fic new.js new.log; then echo "ok   $c: .fic accepted"; else echo "FAIL $c: .fic rejected"; head -20 "$d/new.log.err"; fail=1; fi
}
same elmid; same exposing; same exposingq; same projlist; same listmap; same order; same e3plain
fic e3plainfic
echo "listamb: $n cases, fail=$fail"
exit $fail
