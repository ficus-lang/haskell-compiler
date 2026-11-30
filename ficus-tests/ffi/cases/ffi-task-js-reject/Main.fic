module Main exposing (main)

import Platform
import Task exposing (Task)


extern task "fx_t_div" div : Int -> Int -> Task Int Int


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Task.attempt (\_ -> ()) (div 1 2) )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
