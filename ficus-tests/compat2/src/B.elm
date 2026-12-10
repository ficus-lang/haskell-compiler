port module B exposing (main)

import Shared


port bIn : (String -> msg) -> Sub msg


port bOut : String -> Cmd msg


main : Program () () String
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \s m -> ( m, Cmd.batch [ bOut ("B got " ++ s), Shared.shared s ] )
        , subscriptions = \_ -> bIn identity
        }
