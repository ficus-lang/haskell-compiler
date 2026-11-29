module Main exposing (main)


type alias C comparable =
    { c : comparable }


out : Int
out =
    let
        r : C (Int -> Int)
        r =
            { c = \x -> x + 1 }
    in
    r.c 41


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "out" out |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
