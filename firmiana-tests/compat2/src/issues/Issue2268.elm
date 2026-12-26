module Issue2268 exposing (main)

make list accum =
    case list of
        item :: items ->
            make items ((\_ -> item) :: accum)

        _ ->
            accum


out =
    List.map (\f -> f ()) (make [ 1, 2, 3 ] [])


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
