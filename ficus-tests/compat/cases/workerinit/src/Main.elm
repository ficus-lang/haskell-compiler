module Main exposing (main)

-- COMPAT-a E: the `init` of Platform.worker is a partial application, not a lambda.

import Process
import Task


type Msg
    = Woke


start : Int -> String -> () -> ( Int, Cmd Msg )
start n name _ =
    ( Debug.log name (n * 2), Task.perform (\_ -> Woke) (Process.sleep 50) )


main : Program () Int Msg
main =
    Platform.worker
        { init = start 21 "init"
        , update = \Woke m -> ( Debug.log "woke" (m + 1), Cmd.none )
        , subscriptions = always Sub.none
        }
