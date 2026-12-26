module Main exposing (main)

import Core as List
import List


out : List.List Int
out =
    List.map ((+) 1) [ 1, 2 ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "out" out |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
