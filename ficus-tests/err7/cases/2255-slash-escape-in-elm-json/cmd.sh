# elm/compiler#2255: a JSON escape in a package name of elm.json
sed -i 's#elm/core#elm\\/core#' elm.json
printf 'module Main exposing (main)\n\nmain : Program () () ()\nmain =\n    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n' > src/Main.elm
"$ELM" make src/Main.elm --output=m.js 2>&1 | sed -n '/^-- /,$p'
