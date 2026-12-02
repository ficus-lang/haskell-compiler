module WWorker exposing (main)

-- WEB-html: a plain worker in a page: index.html runs it (no view); its Debug.log lines, at init and after a timer, are the trace.

import Process
import Task


type Msg
    = Woke


main : Program () Int Msg
main =
    Platform.worker
        { init = \_ -> ( Debug.log "init" 1, Task.perform (\_ -> Woke) (Process.sleep 100) )
        , update = \Woke m -> ( Debug.log "woke" (m + 1), Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
