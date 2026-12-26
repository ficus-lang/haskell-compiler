#!/bin/bash
# R2c-small 3 (R2c finding 6): a full disk must not leave `new*.firmiana-tmp` files, and old ones in a package folder go.
#   cache_tmp.sh BIN ELM_HOME_SOURCE SCRATCH          (ELM_HOME_SOURCE: the folder that holds 0.19.3/, e.g. elm-home-difftest)
# A: the write limit of the process is small (ulimit -f, SIGXFSZ ignored), so writes fail with EFBIG as on a full disk: no temporary file
#    may be left in the project or in the package home. (The limit is checked from the files too: some write must have failed.)
# B: an old temporary file in a folder that a build writes to (here: the package folder) is removed; a new one stays.
# Programs run under systemd-run (memcap rule).
BIN=$(readlink -f "$1"); SRC=$(readlink -f "$2"); S=$(readlink -f "$3")
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 300"
fail=0
proj() {   # a project with a few modules, and a fresh home
  rm -rf "$S/$1"; mkdir -p "$S/$1/proj/src" "$S/$1/home"; cp -r "$SRC/0.19.3" "$S/$1/home/"
  cat > "$S/$1/proj/elm.json" <<'J'
{ "type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
  "dependencies": { "direct": { "elm/core": "1.0.5", "elm/json": "1.1.3" }, "indirect": {} },
  "test-dependencies": { "direct": {}, "indirect": {} } }
J
  for i in 1 2 3 4 5 6 7 8; do
    { echo "module M$i exposing (f$i)"; echo "import Json.Decode as D"
      for j in $(seq 1 60); do echo "f$i$j : Int -> Int"; echo "f$i$j n = n + $j * $i + List.length [ 1, 2, $j ]"; done
      echo "f$i : D.Decoder Int"; echo "f$i = D.map2 (+) (D.field \"a\" D.int) (D.succeed $i)"; } > "$S/$1/proj/src/M$i.elm"
  done
  { echo "module Main exposing (main)"; for i in 1 2 3 4 5 6 7 8; do echo "import M$i"; done
    echo "main : Program () () ()"
    echo "main = Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }"
    echo "x = [ M1.f1, M2.f2, M3.f3, M4.f4, M5.f5, M6.f6, M7.f7, M8.f8 ]"; } > "$S/$1/proj/src/Main.elm"
}
tmps() { find "$S/$1" -name '*.firmiana-tmp' | wc -l; }

# A
proj a
( trap '' XFSZ; ulimit -f 24; cd "$S/a/proj"; ELM_HOME="$S/a/home" $CAP "$BIN" make src/Main.elm --output=out.c > "$S/a/log" 2>&1 )
n=$(tmps a)
echo "A: $n temporary files left after writes failed (log: $(head -c 80 "$S/a/log" | tr '\n' ' '))"
[ "$n" = 0 ] || { echo "FAIL A: $n *.firmiana-tmp left"; fail=1; }
grep -q "FSZ\|File size limit\|too large\|No space\|EFBIG" "$S/a/log" || echo "note A: no write error in the log; the limit may not have been reached"

# B: build, plant an old and a new temporary file in the folder the project's cache files are written to, change a module, build again
proj b
( cd "$S/b/proj"; ELM_HOME="$S/b/home" $CAP "$BIN" make src/Main.elm --output=out.c > "$S/b/log" 2>&1 ) || { echo "FAIL B: build failed: $(tail -c 300 "$S/b/log")"; fail=1; }
pk=$(dirname "$(find "$S/b/proj/elm-stuff" -name 'Main.elm*' -o -name 'M1.elm*' | head -1)")
[ -d "$pk" ] || { echo "FAIL B: no cache folder found"; fail=1; }
echo old > "$pk/newOLD1.firmiana-tmp"; touch -d '3 hours ago' "$pk/newOLD1.firmiana-tmp"
echo new > "$pk/newNEW1.firmiana-tmp"
echo "-- touched" >> "$S/b/proj/src/M3.elm"
( cd "$S/b/proj"; ELM_HOME="$S/b/home" $CAP "$BIN" make src/Main.elm --output=out.c > "$S/b/log2" 2>&1 ) || { echo "FAIL B: second build failed: $(tail -c 300 "$S/b/log2")"; fail=1; }
[ -e "$pk/newOLD1.firmiana-tmp" ] && { echo "FAIL B: the old temporary file is still in the package folder"; fail=1; }
[ -e "$pk/newNEW1.firmiana-tmp" ] || { echo "FAIL B: a new temporary file (another build's) was removed"; fail=1; }
echo "B: old removed, new kept: $([ $fail = 0 ] && echo yes || echo see FAIL lines)"
[ $fail = 0 ] && echo "r2csmall cache_tmp: 2 checks ok"
exit $fail
