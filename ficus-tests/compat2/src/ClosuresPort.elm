port module ClosuresPort exposing (main)

import Cases


port go : (() -> msg) -> Sub msg


port out : String -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \_ m -> ( m, out (String.join "\n" Cases.results) )
        , subscriptions = \_ -> go identity
        }
