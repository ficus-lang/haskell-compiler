module Main exposing (main)

import Html exposing (text)


type alias Model =
    { count : Int, name : String }


step : Int -> ( Model, Int )
step n =
    if n > 100 then
        let
            ( model, k ) =
                Debug.todo "later"
        in
        ( { model | count = k }, k )

    else
        ( { count = n, name = "a" }, n )


main =
    let
        _ =
            Debug.log "step" (step 3)
    in
    text "done"
