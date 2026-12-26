module Issue1813 exposing (main)

loop n list =
    if n <= 0 then
        list

    else
        loop (n - 1) ((\() -> n) :: list)


out =
    List.map (\f -> f ()) (loop 3 [])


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
