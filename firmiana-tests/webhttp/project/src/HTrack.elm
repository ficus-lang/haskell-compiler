module HTrack exposing (main)

-- WEB-http: Http.track: Receiving events of a large download (known size, and chunked without a size), Sending events of a large
-- upload, a tracked request whose tracker has no subscriber, fractionSent and fractionReceived

import Common exposing (Msg(..), line, run)
import Http


main =
    run steps [ "dl", "up", "chunked" ]


steps base _ =
    [ Http.request { method = "GET", headers = [], url = base ++ "/big", body = Http.emptyBody, expect = Http.expectWhatever (line "download"), timeout = Nothing, tracker = Just "dl" }
    , Http.request { method = "GET", headers = [], url = base ++ "/chunked", body = Http.emptyBody, expect = Http.expectString (\r -> line "chunked" (Result.map String.length r)), timeout = Nothing, tracker = Just "chunked" }
    , Http.request { method = "POST", headers = [], url = base ++ "/echo", body = Http.stringBody "text/plain" (String.repeat 300000 "u"), expect = Http.expectString (\r -> line "upload" (Result.map String.length r)), timeout = Nothing, tracker = Just "up" }
    , Http.request { method = "GET", headers = [], url = base ++ "/big", body = Http.emptyBody, expect = Http.expectWhatever (line "no subscriber"), timeout = Nothing, tracker = Just "nobody" }
    , Http.request { method = "GET", headers = [], url = base ++ "/text", body = Http.emptyBody, expect = Http.expectString (line "small tracked"), timeout = Nothing, tracker = Just "dl" }
    ]
