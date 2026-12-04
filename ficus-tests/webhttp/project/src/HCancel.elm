module HCancel exposing (main)

-- WEB-http: Http.cancel of a pending request (no answer, no progress after it), cancel of an unknown tracker, a new request with the
-- tracker of the cancelled one, two requests with one tracker (the second replaces the first in the manager's Dict: cancel stops
-- only the second), and a request pending when the program stops (the driver calls app.stop())

import Common exposing (Msg(..), line, run, say)
import Http
import Process
import Task


main =
    run steps [ "c" ]


after ms cmd =
    Task.perform (\_ -> Do cmd) (Process.sleep ms)


slow base label tracker =
    Http.request { method = "GET", headers = [], url = base ++ "/delay/500", body = Http.emptyBody, expect = Http.expectString (line label), timeout = Nothing, tracker = tracker }


steps base _ =
    [ Cmd.batch
        [ slow base "cancelled (must not appear)" (Just "c")
        , after 50 (Cmd.batch [ Http.cancel "c", say "cancel sent", Task.perform (\_ -> Line "after cancel: no answer") (Process.sleep 800) ])
        ]
    , Cmd.batch [ Http.cancel "unknown", Http.get { url = base ++ "/text", expect = Http.expectString (line "after unknown cancel") } ]
    , slow base "same tracker again" (Just "c")
    , Cmd.batch
        [ slow base "first of two (kept)" (Just "c")
        , after 20 (slow base "second of two (must not appear)" (Just "c"))
        , after 80 (Http.cancel "c")
        ]
    , Cmd.batch
        [ Http.request { method = "GET", headers = [], url = base ++ "/big", body = Http.emptyBody, expect = Http.expectWhatever (line "big cancelled (must not appear)"), timeout = Nothing, tracker = Just "c" }
        , after 30 (Cmd.batch [ Http.cancel "c", Task.perform (\_ -> Line "big cancel: no answer") (Process.sleep 800) ])
        ]
    , Cmd.batch [ slow base "pending at stop" Nothing, say "pending request started" , Task.perform (\_ -> Line "stop next") (Process.sleep 10) ]
    ]
