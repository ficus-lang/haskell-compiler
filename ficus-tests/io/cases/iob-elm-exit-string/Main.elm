port module Main exposing (main)

-- IO-b (IO-D4 item 3): a port `exit` whose values are not integers is printed as any other port; the program ends with 0

import Platform


port exit : String -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), exit "bye" )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
