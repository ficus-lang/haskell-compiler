# elm/compiler#2042: an output directory that cannot be written
printf 'module Main exposing (main)\n\nmain : Program () () ()\nmain =\n    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n' > src/Main.elm
mkdir ro; chmod 555 ro
"$ELM" make src/Main.elm --output=ro/sub/main.js > out.txt 2>&1; echo "exit $?"; sed -n '/^-- /,$p' out.txt
