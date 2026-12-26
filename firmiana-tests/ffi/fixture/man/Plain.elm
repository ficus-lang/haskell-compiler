module Main exposing (main)

import Platform


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "plain" (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
