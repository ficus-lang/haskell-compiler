module HErrors exposing (main)

-- WEB-http: BadUrl, NetworkError (a refused connection), Timeout, a timeout that is not reached, Timeout_ and NetworkError_ in a
-- Response, a header the server repeats back, and request headers

import Common exposing (Msg(..), line, run)
import Http


main =
    run steps []


steps base refused =
    [ Http.get { url = "http://exa mple.com/", expect = Http.expectString (line "bad url") }
    , Http.get { url = refused, expect = Http.expectString (line "refused") }
    , Http.request { method = "GET", headers = [], url = base ++ "/delay/600", body = Http.emptyBody, expect = Http.expectString (line "timeout"), timeout = Just 100, tracker = Nothing }
    , Http.request { method = "GET", headers = [], url = base ++ "/delay/20", body = Http.emptyBody, expect = Http.expectString (line "in time"), timeout = Just 2000, tracker = Nothing }
    , Http.request { method = "GET", headers = [], url = base ++ "/delay/600", body = Http.emptyBody, expect = Http.expectStringResponse (line "timeout response") (\r -> Ok (Common.showResponse identity r) |> okOnly), timeout = Just 100, tracker = Nothing }
    , Http.get { url = refused, expect = Http.expectStringResponse (line "refused response") (\r -> Ok (Common.showResponse identity r) |> okOnly) }
    , Http.get { url = "http://exa mple.com/", expect = Http.expectBytesResponse (line "bad url bytes") (\r -> Ok (Common.showResponse (\_ -> "bytes") r) |> okOnly) }
    , Http.request { method = "GET", headers = [ Http.header "X-A" "one", Http.header "X-B" "two", Http.header "X-A" "three" ], url = base ++ "/echo", body = Http.emptyBody, expect = Http.expectString (line "headers"), timeout = Nothing, tracker = Nothing }
    , Http.request { method = "GET", headers = [], url = base ++ "/delay/600", body = Http.emptyBody, expect = Http.expectString (line "timeout zero is none"), timeout = Just 0, tracker = Nothing }
    ]


okOnly : Result () String -> Result () String
okOnly r =
    r

