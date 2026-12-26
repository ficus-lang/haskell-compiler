module Main exposing (main)

-- COMPAT-a C3: "." as the source directory also holds elm-stuff/firmiana-overlay.

import Helper


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "sum" (Helper.sum (List.range 1 10)) |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
