module Closures exposing (main)

import Cases


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        List.foldl (\s n -> Debug.log "r" s |> always n) 0 Cases.results
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
