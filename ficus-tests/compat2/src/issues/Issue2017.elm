module Issue2017 exposing (main)

windDown : Int -> (Int -> Bool) -> Bool
windDown value continuation =
    if value > 0 then
        windDown (value - 1) (\newValue -> continuation newValue)

    else
        continuation value


out =
    windDown 5 (\v -> v == 0)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "r" out
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
