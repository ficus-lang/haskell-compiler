#!/bin/bash
# prelude1/run.sh NEWELM ELM_HOME WORK [BASEELM] : PRELUDE-1 (packages request 17). A `.fic` module sees the built-in type `Vector`
# without `import Vector exposing (Vector)`. Cases are built to JavaScript with NEWELM and run with node. BASEELM (default
# bin/elmficRP6, ficus 2c3bc625) is the binary without the prelude import: programs that do not use `Vector` must give identical JS.
# Also runs listamb/run.sh (the List.List cases).
R=$(cd "$(dirname "$0")/../../.." && pwd); H=$(cd "$(dirname "$0")" && pwd); SP_REPO=$H/../..; . "$H/../safepath.sh"
NEW=$(realpath "$1"); EH=$(realpath "$2"); W=$(realpath -m "$3"); BASE=$(realpath "${4:-$R/bin/elmficRP6}"); REF=$R/bin/elm0193
mkdir -p "$W"; fail=0; n=0
build() { # binary dir main out log
  (cd "$2" && ELM_HOME=$EH "$SAFE" "$1" make "src/$3" --output="$4" > "$5" 2> "$5.err")
}
fresh() { local d=$W/$1; rm -rf "$d"; cp -r "$H/$1" "$d"; rm -rf "$d/elm-stuff"; }
runs() { # case main expected-output: accepted by NEW, node prints the expected value
  local c=$1 d=$W/$1; n=$((n+1)); fresh $c
  if ! build "$NEW" "$d" $2 new.js new.log; then echo "FAIL $c: rejected"; head -12 "$d/new.log.err"; fail=1; return; fi
  local out; out=$(cd "$d" && node -e 'var m=require("./new.js"); m.Elm.Main.init({flags:null})' 2>&1 | tail -n 1)
  if [ "$out" = "out: $3" ]; then echo "ok   $c: accepted, prints $3"; else echo "FAIL $c: prints '$out', expected 'out: $3'"; fail=1; fi
}
rejects() { # case main text: rejected by NEW with the text in the report
  local c=$1 d=$W/$1; n=$((n+1)); fresh $c
  if build "$NEW" "$d" $2 new.js new.log; then echo "FAIL $c: accepted"; fail=1
  elif grep -q "$3" "$d/new.log.err" "$d/new.log"; then echo "ok   $c: rejected ($3)"; else echo "FAIL $c: rejected without '$3'"; head -8 "$d/new.log.err"; fail=1; fi
}
samejs() { # case: JS of NEW equals JS of BASE (the program does not use Vector)
  local c=$1 d=$W/$1; n=$((n+1)); fresh $c
  build "$BASE" "$d" Main.fic base.js base.log; rb=$?; rm -rf "$d/elm-stuff"
  build "$NEW" "$d" Main.fic new.js new.log; rn=$?
  if [ $rb -eq 0 ] && [ $rn -eq 0 ] && cmp -s "$d/base.js" "$d/new.js"; then echo "ok   $c: JS identical to the base binary"; else echo "FAIL $c: base $rb new $rn or JS differs"; fail=1; fi
}
nokernel() { # case: the JS of NEW has no Vector kernel code
  local c=$1 d=$W/$1; n=$((n+1))
  if grep -q "FicVector\|_FicVec\|fic_vector" "$d/new.js"; then echo "FAIL $c: JS contains Vector code"; fail=1; else echo "ok   $c: JS has no Vector code"; fi
}
runs bare Main.fic '[1,2,3,4]'
runs aliasimp Main.fic '[5,6]'
runs localtype Main.fic '7'
runs localalias Main.fic '8'
runs explicit Main.fic '9'
runs none Main.fic '42'
runs comment Main.fic '42'
runs annot Main.fic '42'
samejs none; samejs comment
nokernel none; nokernel comment; nokernel annot
cmp -s "$W/annot/new.js" "$W/none/new.js" && echo "ok   annot: JS identical to none" || { echo "FAIL annot: JS differs from none"; fail=1; }; n=$((n+1))
rejects projvec Main.fic "cannot find a \`Vector\` type"
# a .elm module follows elm0193: same verdict and the same text
c=elmmod; d=$W/$c; n=$((n+1)); fresh $c
build "$REF" "$d" Main.elm ref.js ref.log; rv=$?; rm -rf "$d/elm-stuff"; build "$NEW" "$d" Main.elm new.js new.log; nv=$?
if [ $rv -ne 0 ] && [ $nv -ne 0 ] && diff <(sed 's/elm0193//' "$d/ref.log.err") <(cat "$d/new.log.err") > /dev/null; then echo "ok   $c: rejected by both, same text"; else echo "FAIL $c: verdict $rv/$nv or text differs"; diff "$d/ref.log.err" "$d/new.log.err" | head; fail=1; fi
bash "$H/../listamb/run.sh" "$NEW" "$EH" "$W/listamb" | tail -12 || fail=1
echo "prelude1: $n cases, fail=$fail"
exit $fail
