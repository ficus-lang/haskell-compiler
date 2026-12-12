# elm/compiler#2092: a form feed, a no-break space and a zero width space where the parser stops
build() { "$ELM" make src/Main.elm --output=m.js 2>&1 | sed -n '/^-- /,$p'; }
printf 'module Main exposing (main)\n\nout\014 =\n    1\n' > src/Main.elm; build
printf 'module Main exposing (main)\n\nout =\302\240 1\n' > src/Main.elm; build
printf 'module Main exposing (main)\n\nout =\n    [ 1\342\200\213 ]\n' > src/Main.elm; build
