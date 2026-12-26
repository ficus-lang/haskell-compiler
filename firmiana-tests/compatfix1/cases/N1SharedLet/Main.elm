module Main exposing (main)

import Html exposing (text)



-- INTEG-13: the right hand side of the second destructuring let uses `w`, whose number variable that pattern decides; a lambda uses
-- `w` at Box Float. COMPAT-fix1 made two copies of the first pattern (Int for that right hand side, Float for the lambda) and the
-- second pattern read the Int copy as a Float (gcc and clang printed different numbers). The value is small so that Firmiana's default
-- (Int, see docs/NUMLET-NOTE.md) prints what Elm prints.


type Box a
    = Box a Int


shared : Int -> ( Int, Box Float, Float )
shared n =
    let
        { w, k } =
            { w = Box (2 ^ 3) 1, k = 7 }

        (Box v _) =
            w
    in
    (\_ -> ( n + k, w, v )) ()


main =
    let
        _ =
            Debug.log "shared" (shared 2)
    in
    text "done"
