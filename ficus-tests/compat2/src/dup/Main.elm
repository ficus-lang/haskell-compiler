port module Main exposing (main)

import Other


port income : (String -> msg) -> Sub msg


main : Program () () ()
main =
    Platform.worker { init = \_ -> ( (), Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.batch [ income (\_ -> ()), Other.sub ] }
