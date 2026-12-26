#!/bin/sh
# elmmode/mainfree.sh NEWELM ELM_HOME WORK : FIX-main14. An unannotated `main` with free type variables (msg, and the model:
# phantom, number, comparable, compappend, a marked `==` variable) builds to C and, with WASI_SDK_PATH, to WASM; each worker's
# stdout equals that of elm0193's JS under node. Static: `main = Html.text ".."` without an annotation (C only, stated output).
H=$(cd "$(dirname "$0")" && pwd); R=$(cd "$H/../../.." && pwd); SP_REPO=$H/../..; . "$H/../safepath.sh"
NEW=$(realpath "$1"); EH=$(realpath "$2"); W=$(realpath -m "$3"); REF=$R/bin/elm0193
rm -rf "$W"; mkdir -p "$(dirname "$W")"; cp -r "$H/mainfree" "$W"; rm -rf "$W/elm-stuff"; fail=0; legs="C"
[ -n "$WASI_SDK_PATH" ] && legs="C, WASM"
cd "$W" || exit 1
make() { ELM_HOME=$EH "$SAFE" "$1" make "src/$2.elm" $3 --output="$4" > "$4.log" 2>&1; }
bad() { echo "FAIL mainfree $1: $2"; [ -f "$3" ] && head -20 "$3"; fail=1; }
for p in Phantom Number Compare Append Equal; do
  rm -rf elm-stuff; make "$REF" $p "" $p.js || { bad $p "elm0193 rejects" $p.js.log; continue; }
  node -e "require('./$p.js').Elm.$p.init()" > $p.ref 2> $p.ref.err && [ -s $p.ref ] || { bad $p "elm0193 program fails" $p.ref.err; continue; }
  rm -rf elm-stuff; make "$NEW" $p "" $p.c || { bad $p "C build" $p.c.log; continue; }
  gcc -O1 -ffp-contract=off -o $p.exe $p.c -lm > $p.cc.log 2>&1 || { bad $p "gcc" $p.cc.log; continue; }
  ./$p.exe > $p.out 2> $p.err && cmp -s $p.ref $p.out || { bad $p "C output differs from elm0193" $p.out; continue; }
  if [ -n "$WASI_SDK_PATH" ]; then
    make "$NEW" $p --target=wasm $p.wasm || { bad $p "WASM build" $p.wasm.log; continue; }
    ${WASMTIME:-wasmtime} run $p.wasm > $p.wout 2> $p.werr && cmp -s $p.ref $p.wout || { bad $p "WASM output differs from elm0193" $p.werr; continue; }
  fi
  echo "ok   mainfree $p: $legs = elm0193"
done
rm -rf elm-stuff
if make "$NEW" Static "" Static.c && gcc -O1 -ffp-contract=off -o Static.exe Static.c -lm > Static.cc.log 2>&1 && ./Static.exe > Static.out 2> Static.err && grep -qx static Static.out; then echo "ok   mainfree Static: C"
else bad Static "C build or output" Static.c.log; fi
exit $fail
