#!/bin/bash
# DX0: the `ficus` command as a product: init, make to HTML and to a native executable, run, a missing C compiler.
#   [BIN=elmficDX0] [REF=elmficR1] [S=scratch dir] ficus-tests/dx0/run.sh        (BIN, REF: names in bin/ or paths)
# Works in a new directory under S (default the temp directory), removed at the end unless KEEP=1, with a fresh copy of elm-home-difftest/0.19.3 as FICUS_HOME; `ficus` on PATH is a link to BIN.
# The C compiler is gcc (CC is set here). Prints `ok`/`FAIL` lines, then `dx0: N checks, M failed`; exit 1 on a failure.
set -u
W=$(cd "$(dirname "$0")/../../.." && pwd)
bin() { case $1 in /*) echo "$1";; */*) realpath "$1";; *) echo "$W/bin/$1";; esac; }
B=$(bin "${BIN:-elmficDX0}"); R=$(bin "${REF:-elmficR1}")
TD=$(cd "$(dirname "$0")/.." && pwd)     # ficus-tests (identity_expect.py)
RN=$(basename "$R"); [ "$RN" = ficus ] && RN="merge base $(basename "$(dirname "$R")" | cut -c1-8)"    # GATES-identity: idref.py's build
S=$(mktemp -d "${S:-${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}}/dx0.XXXXXX")
trap '[ -n "${KEEP:-}" ] || rm -rf "$S"' EXIT
mkdir -p "$S/pbin" "$S/home"; ln -sf "$B" "$S/pbin/ficus"
cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$S/home/"
export FICUS_HOME=$S/home PATH=$S/pbin:$PATH CC=gcc TMPDIR=$S/tmp; mkdir -p "$TMPDIR"
unset FIC_FLAGS FIC_FLAGS_FILE ELM_HOME
n=0; bad=0
python3 "$TD/identity_expect.py" check 2>&1 || exit 2     # a refused line of identity-expect.txt fails the step, also when nothing differs
case "$(clang -dumpmachine 2>/dev/null)" in *wasm32*) echo "FAIL clang targets wasm32: put the native clang first in PATH"; exit 2;; esac     # W1: a wasi-sdk early in PATH
check() { n=$((n+1)); if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; bad=$((bad+1)); fi; }
# GATES-identity: a check against REF; a difference listed in ficus-tests/identity-expect.txt (PROGRAM MODE) passes, saying so
idcheck() { n=$((n+1)); if eval "$4"; then echo "ok   $1"; elif why=$(python3 "$TD/identity_expect.py" has "$2" "$3"); then echo "ok   $1 (listed: $why)"
  else echo "FAIL $1"; bad=$((bad+1)); fi; }

# 1. init: Elm's elm.json, src/Main.fic, .gitignore
P=$S/proj; mkdir -p "$P"; cd "$P"
echo y | ficus init > "$S/init.txt" 2>&1; e=$?
check "init exit 0" '[ $e -eq 0 ]'
check "init wrote elm.json (application, elm/core, elm/browser, elm/html direct)" \
  'grep -q "\"type\": \"application\"" elm.json && grep -q "\"elm/browser\"" elm.json && grep -q "\"elm/html\"" elm.json && grep -q "\"elm/core\"" elm.json'
check "init wrote src/Main.fic" '[ -s src/Main.fic ] && grep -q "Browser.sandbox" src/Main.fic'
check "init wrote .gitignore (elm-stuff)" '[ "$(cat .gitignore)" = elm-stuff ]'
check "init again refused (elm.json exists)" '! (echo y | ficus init > /dev/null 2>&1)'

# 2. the counter to HTML, equal to REF's HTML of the same program (in a copy of the project: the two do not share elm-stuff)
cp -r "$P" "$S/projref"
ficus make src/Main.fic --output=main.html > "$S/html.txt" 2>&1
check "make src/Main.fic --output=main.html" '[ -s main.html ]'
(cd "$S/projref" && "$R" make src/Main.fic --output=main.html > /dev/null 2>&1)
idcheck "HTML equal to $RN" counter html 'cmp -s main.html "$S/projref/main.html"'

# 3. a native program: make --output=NAME, its output; the same as REF's .c built by hand (the audit's recipe); --output=x.c as before
cat > src/Hello.fic <<'EOF'
port module Hello exposing (main)


port output : String -> Cmd msg


main : Program (List String) () ()
main =
    Platform.worker
        { init = \args -> ( (), output ("Hello from Ficus! " ++ String.join "|" args) )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
EOF
cp src/Hello.fic "$S/projref/src/"
ficus make src/Hello.fic --output=hello > "$S/native.txt" 2>&1
check "make --output=hello exit 0, executable" '[ -x hello ]'
check "make --output=hello reports the executable" 'grep -q "> hello" "$S/native.txt"'
check "C kept at elm-stuff/ficus-native/hello.c" '[ -s elm-stuff/ficus-native/hello.c ]'
check "hello prints" '[ "$(FIC_FLAGS="[\"a\"]" ./hello)" = "Hello from Ficus! a" ]'
(cd "$S/projref" && "$R" make src/Hello.fic --output=r.c > /dev/null 2>&1 && gcc -std=c99 -O2 -ffp-contract=off -w r.c -o r -lm)
idcheck "hello output equal to $RN .c + gcc" hello run '[ "$(FIC_FLAGS="[\"a\"]" ./hello)" = "$(cd "$S/projref" && FIC_FLAGS="[\"a\"]" ./r)" ]'
ficus make src/Hello.fic --output=h.c > /dev/null 2>&1
(cd "$S/projref" && "$R" make src/Hello.fic --output=h.c > /dev/null 2>&1)
# RT-inline: with `* * RUNTIME` in identity-expect.txt both C texts are compared with the embedded runtime text cut out (runtime_cut.py; unchanged copies when off)
idcheck "--output=x.c equal to $RN" hello c 'python3 "$TD/runtime_cut.py" cut h.c h.cut "$(basename "$B")" && python3 "$TD/runtime_cut.py" cut "$S/projref/h.c" "$S/projref/h.cut" "ref $RN" && cmp -s h.cut "$S/projref/h.cut"'
ficus make src/Hello.fic --output=hellodbg --debug > /dev/null 2>&1
check "--debug builds with debug information" 'file hellodbg | grep -q "with debug_info"'

# 4. run: output, arguments after --, stdout only the program's, exit codes passed through, nothing left in TMPDIR
check "run" '[ "$(ficus run src/Hello.fic -- x "y z" 2>/dev/null)" = "Hello from Ficus! x|y z" ]'
check "run with clang" '! command -v clang > /dev/null || [ "$(ficus run src/Hello.fic --cc=clang -- c 2>/dev/null)" = "Hello from Ficus! c" ]'
# IO-b (IO-D4 item 1): the runtime gives argv as the flags unless FIC_FLAGS / FIC_FLAGS_FILE is set, in a built executable and in run alike
check "run: FIC_FLAGS wins over -- args (IO-b)" '[ "$(FIC_FLAGS="[\"f\"]" ficus run src/Hello.fic -- x 2>/dev/null)" = "Hello from Ficus! f" ]'
check "built executable: argv as flags (IO-b)" '[ "$(./hello a "b c")" = "Hello from Ficus! a|b c" ]'
cat > "$S/fakecc" <<'EOF'
#!/bin/sh
# a stand-in C compiler: the "executable" it writes exits with $FAKE_EXIT or kills itself with $FAKE_SIG
while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done
printf '#!/bin/sh\n[ -n "$FAKE_SIG" ] && kill -$FAKE_SIG $$\nexit ${FAKE_EXIT:-0}\n' > "$out"; chmod +x "$out"
EOF
chmod +x "$S/fakecc"
FAKE_EXIT=3 ficus run src/Hello.fic --cc="$S/fakecc" > /dev/null 2>&1; e=$?
check "run passes exit code 3 through" '[ $e -eq 3 ]'
FAKE_SIG=TERM ficus run src/Hello.fic --cc="$S/fakecc" > /dev/null 2>&1; e=$?
check "run passes SIGTERM through as 143" '[ $e -eq 143 ]'
ficus run src/Nope.fic > /dev/null 2>&1; e=$?
check "run of a missing file exits 1" '[ $e -eq 1 ]'
check "run leaves nothing in TMPDIR" '[ -z "$(ls -A "$TMPDIR")" ]'

# 5. no C compiler: one clear message, exit 1, nothing built
rm -f hello2
CC=nonexistent ficus make src/Hello.fic --output=hello2 > "$S/nocc.txt" 2>&1; e=$?
check "CC=nonexistent: exit 1" '[ $e -eq 1 ]'
check "CC=nonexistent: NO C COMPILER naming the compiler" 'grep -q "NO C COMPILER" "$S/nocc.txt" && grep -q "cannot find \`nonexistent\` (from the CC environment variable)" "$S/nocc.txt"'
check "CC=nonexistent: nothing compiled, no executable" '! grep -q Compiling "$S/nocc.txt" && [ ! -e hello2 ]'
CC=nonexistent ficus run src/Hello.fic > "$S/nocc2.txt" 2>&1; e=$?
check "CC=nonexistent run: exit 1, same message" '[ $e -eq 1 ] && grep -q "NO C COMPILER" "$S/nocc2.txt"'
ficus make src/Hello.fic --output=hello2 --cc=false > "$S/ccfail.txt" 2>&1; e=$?
check "a failing C compiler: exit 1, C COMPILER FAILED" '[ $e -eq 1 ] && grep -q "C COMPILER FAILED" "$S/ccfail.txt"'

# 6. init --package
Q=$S/pkg; mkdir -p "$Q"; cd "$Q"
echo y | ficus init --package > /dev/null 2>&1
check "init --package: package elm.json with elm/core only, src/, no Main.fic" \
  'grep -q "\"type\": \"package\"" elm.json && grep -q "\"elm/core\": \"1.0.5 <= v < 2.0.0\"" elm.json && ! grep -q elm/html elm.json && [ -d src ] && [ ! -e src/Main.fic ]'

# 7. FIX-stuff: elm0193 and Ficus in the same project never share elm-stuff (Ficus uses elm-stuff/<version>-ficus*, Elm its own
#    elm-stuff/<version>); elm0193's JS is byte identical before and after Ficus builds, in both orders, and runs
E=$W/bin/elm0193
for order in elm-first ficus-first; do
  F=$S/shared-$order; mkdir -p "$F/src"; cd "$F"
  cp "$P/elm.json" .
  cat > src/Main.elm <<'EOF'
port module Main exposing (main)


port output : String -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), output ("shared " ++ String.fromInt (List.sum [ 1, 2, 3 ])) )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
EOF
  cat > run.cjs <<'EOF'
const {Elm} = require(process.argv[2]); Elm.Main.init({flags: null}).ports.output.subscribe(s => console.log(s));
EOF
  elm1() { ELM_HOME=$S/home "$E" make src/Main.elm --output="$1" > /dev/null 2>&1; }
  [ $order = elm-first ] && elm1 e1.js
  ficus make src/Main.elm --output=f.js > /dev/null 2>&1; fj=$?
  [ $order = ficus-first ] && elm1 e1.js
  elm1 e2.js
  [ $order = ficus-first ] && ficus make src/Main.elm --output=f2.js > /dev/null 2>&1 && cp f2.js f.js
  ficus make src/Main.elm --output=fc > /dev/null 2>&1; fc=$?
  ficus make src/Main.elm --target=wasm --output=fw.wasm > /dev/null 2>&1; fw=$?
  elm1 e3.js
  check "shared $order: elm0193 JS byte identical around Ficus JS, C, WASM builds" '[ -s e1.js ] && cmp -s e1.js e2.js && cmp -s e1.js e3.js'
  check "shared $order: elm0193 JS runs" '[ "$(node run.cjs ./e3.js)" = "shared 6" ]'
  check "shared $order: Ficus JS, C and WASM built and run" '[ $fj -eq 0 ] && [ "$(node run.cjs ./f.js)" = "shared 6" ] && [ $fc -eq 0 ] && [ "$(./fc)" = "shared 6" ] && [ $fw -eq 0 ] && [ "$(wasmtime fw.wasm)" = "shared 6" ]'
  check "shared $order: Elm writes only elm-stuff/0.19.3, Ficus only 0.19.3-ficus*" \
    '[ "$(ls elm-stuff | grep "^0\.19" | grep -v "^0\.19\.3$" | grep -v "^0\.19\.3-ficus" | wc -l)" -eq 0 ] && [ -d elm-stuff/0.19.3 ] && [ -d elm-stuff/0.19.3-ficus ]'
done

echo "dx0: $n checks, $bad failed"
[ $bad -eq 0 ]
