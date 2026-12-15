module Main exposing (main)

import Html exposing (text)


type alias Model =
    { count : Int, name : String }


type Pair a b
    = Pair a b


-- a name whose whole type is a variable, read as a struct, in other patterns
step : Int -> List Model
step n =
    if n > 100 then
        let
            (( (_ as m), ( p, q ) ) as whole) =
                Debug.todo "nested"

            (Pair c d) =
                Debug.todo "constructor"

            later k =
                { c | count = k + Tuple.first d }
        in
        [ { m | count = p }, { q | name = "q" }, later 1, Tuple.first whole ]

    else
        [ { count = n, name = "a" } ]


main =
    let
        _ =
            Debug.log "step" (step 3)
    in
    text "done"
