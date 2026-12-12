# elm/compiler#2264: --report=json with a corrupt cache file prints JSON only; without it the box stays
printf 'module Main exposing (main)\n\nmain : Program () () ()\nmain =\n    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n' > src/Main.elm
"$ELM" make src/Main.elm --output=m.js > /dev/null 2>&1
f=$(find elm-stuff -name i.dat | head -1); : > "$f"
echo "-- touched" >> src/Main.elm
"$ELM" make src/Main.elm --output=m.js --report=json > /dev/null 2> err.txt; echo "exit $?"
python3 -c 'import json; json.load(open("err.txt")); print("valid JSON")'
cat err.txt; echo
: > "$f"; echo "-- touched" >> src/Main.elm
"$ELM" make src/Main.elm --output=m.js 2>&1 > /dev/null | head -3
