# elm/compiler#2136: an incoming port declared with Cmd
printf 'port module Main exposing (main)\n\nport incoming : (String -> msg) -> Cmd msg\n\nout = 1\n' > src/Main.elm
"$ELM" make src/Main.elm --output=m.js 2>&1 | sed -n '/^-- /,$p'
