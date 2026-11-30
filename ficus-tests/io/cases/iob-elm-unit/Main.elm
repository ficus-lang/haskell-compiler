port module Main exposing (main)

-- IO-b (IO-D4 item 1): `()` flags accept the argv list; no `exit` port: the program ends by the loop rule with 0

import Platform


port output : String -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), output "unit flags" )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
