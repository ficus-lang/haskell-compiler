#!/bin/sh
# REPL-BITS: the self-hosted compiler of this job (NAME-e1 in the main tree's nq/bin, kept by the step fixedpoint) on the tests of
# this branch: the repl's bitwise operators, --version and help, and a project cache folder that cannot be seen (a dangling link,
# which stands on Linux for a folder that icacls denies on Windows: no "createDirectory: already exists"). A run: step of nq.
R=$(pwd); W=$(cd "$R/.." && pwd); E1=$W/ficcus-haskell-compiler/nq/bin/replbits-e1
[ -x "$E1" ] || { echo "FAIL replbits-self: no $E1 (the step fixedpoint did not pass)"; exit 1; }
D=$(mktemp -d /home/gordon/claude-tmp/replbits-self-XXXXXX); trap 'rm -rf "$D"' EXIT
export TMPDIR="$D"; SP_REPO=$R; . "$R/firmiana-tests/safepath.sh"; rc=0
home() { mkdir -p "$D/$1" && cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$D/$1/" && echo "$D/$1"; }
CLAUDE_CODE_TMPDIR="$D" python3 firmiana-tests/bitops/run.py --elm "$E1" --safe "$SAFE" --elm-home "$(home bitops)" --only Repl || rc=1
python3 firmiana-tests/playground/help_check.py --firmiana "$E1" > "$D/help.txt" 2>&1 || rc=1
grep -E "^(FAIL|help:)|--version" "$D/help.txt"
p=$D/cache; mkdir -p $p/src
printf '{"type":"application","source-directories":["src"],"elm-version":"0.19.3","dependencies":{"direct":{"elm/core":"1.0.5"},"indirect":{"elm/json":"1.1.3"}},"test-dependencies":{"direct":{},"indirect":{}}}\n' > $p/elm.json
printf 'module Main exposing (main)\n\nmain : Program () () ()\nmain =\n    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n' > $p/src/Main.elm
h=$(home make)
if (cd $p && ELM_HOME=$h "$E1" make src/Main.elm --output=main.js > first.txt 2>&1); then
  rm -rf $p/elm-stuff/0.19.3-firmiana; ln -s $p/nowhere/x $p/elm-stuff/0.19.3-firmiana
  (cd $p && ELM_HOME=$h "$E1" make src/Main.elm --output=main.js > second.txt 2>&1)
  if grep -q "createDirectory: already exists" $p/second.txt || ! grep -q "0.19.3-firmiana/lock" $p/second.txt; then
    echo "FAIL replbits-self: a cache folder that cannot be seen"; head -20 $p/second.txt; rc=1
  else echo "ok   replbits-self: a cache folder that cannot be seen is left to the next write (the report names the lock file)"; fi
else echo "FAIL replbits-self: the first make"; head -20 $p/first.txt; rc=1; fi
[ $rc -eq 0 ] && echo "replbits-self: passed" || echo "replbits-self: FAILED"
exit $rc
