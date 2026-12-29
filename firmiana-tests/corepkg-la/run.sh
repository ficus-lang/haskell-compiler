#!/bin/bash
# corepkg-la/run.sh NEWELM ELM_HOME WORK : the core package of elm-explorations/linear-algebra (core-packages/, G43).
#   t/ holds three test programs of packages/linear-algebra (commit ebb2410) and their Support module; t/elm.json DEPENDS on
#   elm-explorations/linear-algebra 1.0.3. elm0193 builds each to JavaScript with the original package (the reference);
#   NEWELM builds a .fmn copy to C and to WASM (WASI command; needs WASI_SDK_PATH), which must say that it replaced the
#   package; the trace (C and WASM: stderr followed by stdout) must equal the reference's byte for byte.
#   Elm and Firmiana get private copies of ELM_HOME.
R=$(cd "$(dirname "$0")/../../.." && pwd); H=$(cd "$(dirname "$0")" && pwd)
NEW=$(realpath "$1"); EH=$(realpath "$2"); W=$(realpath -m "$3"); OLD=$R/bin/elm0193
CAP=("$H/../capped" --user --scope --quiet -p MemoryMax=4G -p MemorySwapMax=0 timeout -k 5 600)
wasmtime=$(command -v wasmtime || echo "$HOME/.wasmtime/bin/wasmtime")
SAID="Firmiana: elm-explorations/linear-algebra 1.0.3 is replaced by the core package"
mkdir -p "$W"; rm -rf "$W/home"; mkdir -p "$W/home"
cp -r --reflink=auto "$EH" "$W/home/elm"; cp -r --reflink=auto "$EH" "$W/home/fmn"
n=0; failed=0
fail() { echo "FAIL $1: $2"; failed=$((failed+1)); }
project() { # dir ext program
  rm -rf "$1"; mkdir -p "$1/src"; cp "$H/t/elm.json" "$1/"
  cp "$H/t/Support.elm" "$1/src/Support.$2"; cp "$H/t/$3.elm" "$1/src/$3.$2"
}
build() { # dir home log args...
  local d=$1 h=$2 log=$3; shift 3
  (cd "$d" && "${CAP[@]}" env ELM_HOME="$h" FIRMIANA_HOME="$h" "$@") > "$log" 2>&1
}
# leg PROGRAM TARGET FILE OUTPUT-ARGS... -- RUN-COMMAND...
leg() {
  local p=$1 t=$2 d="$W/$1/$2" args=() rc; shift 2; n=$((n+1))
  while [ "$1" != -- ]; do args+=("$1"); shift; done; shift
  project "$d" fmn "$p"
  if ! build "$d" "$W/home/fmn" "$d/build.log" "$NEW" make "src/$p.fmn" "${args[@]}"; then fail "$p $t" "build failed"; head -20 "$d/build.log"; return; fi
  # DEV-1: production C: --output=prog would be a development build, and --optimize refuses the programs' Debug
  if [ "$t" = c ] && ! build "$d" "$W/home/fmn" "$d/cc.log" gcc -std=c99 -ffp-contract=off -O2 prog.c -o prog -lm; then fail "$p $t" "gcc failed"; head -20 "$d/cc.log"; return; fi
  if ! grep -qF "$SAID" "$d/build.log"; then fail "$p $t" "the package was not replaced by the core package"; return; fi
  (cd "$d" && "${CAP[@]}" "$@" > out 2> err); rc=$?
  cat "$d/err" "$d/out" > "$d/trace"
  if [ $rc -ne 0 ]; then fail "$p $t" "run exit $rc"; head -5 "$d/err"
  elif ! cmp -s "$W/$p/ref/trace" "$d/trace"; then fail "$p $t" "trace differs"; diff "$W/$p/ref/trace" "$d/trace" | head -10
  else echo "ok   $p $t ($(wc -l < "$d/trace") lines)"; fi
}
for p in V3Basic M4Inverse VecSweep; do
  d=$W/$p/ref; project "$d" elm "$p"
  if build "$d" "$W/home/elm" "$d/build.log" "$OLD" make "src/$p.elm" --output=ref.js &&
     (cd "$d" && "${CAP[@]}" node -e 'require("./ref.js").Elm[process.argv[1]].init()' "$p" > trace 2> err) && [ -s "$d/trace" ]; then
    leg "$p" c --output=prog.c -- ./prog
    leg "$p" wasm --target=wasm --output=prog.wasm -- "$wasmtime" run prog.wasm
  else n=$((n+2)); fail "$p" "reference build or run failed"; failed=$((failed+1)); head -20 "$d/build.log" "$d/err" 2>/dev/null; fi
done
echo "corepkg-la: $n results, $failed failed"
[ $failed -eq 0 ]
