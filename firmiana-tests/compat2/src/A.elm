port module A exposing (main)

import Shared


port aIn : (String -> msg) -> Sub msg


port aOut : String -> Cmd msg


main : Program () () String
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \s m -> ( m, Cmd.batch [ aOut ("A got " ++ s), Shared.shared s ] )
        , subscriptions = \_ -> aIn identity
        }
