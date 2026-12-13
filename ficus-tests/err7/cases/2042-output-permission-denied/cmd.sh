# elm/compiler#2042: an output directory that cannot be written
printf 'module Main exposing (main)\n\nmain : Program () () ()\nmain =\n    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n' > src/Main.elm
mkdir ro; chmod 555 ro
"$ELM" make src/Main.elm --output=ro/sub/main.js > out.txt 2>&1; echo "exit $?"; sed -n '/^-- /,$p' out.txt
# during the build, while the progress line is live: the report, not a deadlock on the progress lock
chmod -R u+w ro; "$ELM" make src/Main.elm --output=m.js > /dev/null 2>&1; echo "-- touched" >> src/Main.elm
# CACHE-4: a read-only cache file is replaced (a temporary file renamed over it), so this build succeeds
chmod 444 elm-stuff/0.19.3*/d.dat elm-stuff/0.19.3*/i.dat elm-stuff/0.19.3*/o.dat
"$ELM" make src/Main.elm --output=m.js > out.txt 2>&1; echo "exit $?"
# a read-only cache folder cannot take a new file: the report names d.dat
echo "-- touched again" >> src/Main.elm; touch elm.json     # a newer elm.json: the details (d.dat) are written first
chmod 555 elm-stuff/0.19.3*
"$ELM" make src/Main.elm --output=m.js > out.txt 2>&1; echo "exit $?"; sed 's/.*-- PERMISSION/-- PERMISSION/' out.txt | sed -n '/^-- /,$p'
