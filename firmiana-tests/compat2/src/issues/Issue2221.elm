module Issue2221 exposing (main)

g : Int -> (Int -> a) -> a
g value cont =
    case value of
        1 ->
            cont 1

        _ ->
            g (value - 1) (\result -> cont (result * value))


out =
    g 6 identity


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
