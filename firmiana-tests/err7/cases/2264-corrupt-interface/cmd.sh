# INTEG-42 (beside elm/compiler#2264): a damaged interface file of a module (Foo.elmi) ends in the CORRUPT CACHE report and
# exit status 1, with and without --report=json, at each later build too (before: the box, then an internal error)
printf 'module Foo exposing (x)\n\n\nx : Int\nx =\n    1\n' > src/Foo.elm
printf 'module Main exposing (main)\n\nimport Foo\n\n\ny : Int\ny =\n    Foo.x\n\n\nmain : Program () () ()\nmain =\n    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n' > src/Main.elm
"$ELM" make src/Main.elm --output=m.js > /dev/null 2>&1
f=$(find elm-stuff -name Foo.elmi | head -1); : > "$f"
echo "-- touched" >> src/Main.elm
"$ELM" make src/Main.elm --output=m.js --report=json > /dev/null 2> err.txt; echo "exit $?"
python3 -c 'import json; json.load(open("err.txt")); print("valid JSON")'
cat err.txt; echo
rm -f m.js
"$ELM" make src/Main.elm --output=m.js > /dev/null 2> err.txt; echo "exit $?"
grep -v "Please report" err.txt   # (that line changes with the beta)
test -e m.js || echo "no m.js"
