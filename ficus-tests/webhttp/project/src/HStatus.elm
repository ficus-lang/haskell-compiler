module HStatus exposing (main)

-- WEB-http: BadStatus for 4xx and 5xx, GoodStatus for 204 and 299, the Response and its Metadata (headers Dict, a repeated header,
-- statusText, responseURL after a redirect)

import Common exposing (Msg(..), line, run)
import Http


main =
    run steps []


steps base _ =
    let
        response label url =
            Http.get { url = base ++ url, expect = Http.expectStringResponse (line label) (\r -> asResult (Ok (Common.showResponse identity r))) }
    in
    [ Http.get { url = base ++ "/status/404", expect = Http.expectString (line "404") }
    , Http.get { url = base ++ "/status/500", expect = Http.expectString (line "500") }
    , Http.get { url = base ++ "/status/204", expect = Http.expectString (line "204") }
    , Http.get { url = base ++ "/status/299", expect = Http.expectString (line "299") }
    , Http.get { url = base ++ "/status/300", expect = Http.expectString (line "300") }
    , response "response headers" "/headers"
    , response "response 404" "/status/404"
    , response "response redirect" "/redirect"
    , response "response 503" "/status/503"
    ]


asResult : Result () String -> Result () String
asResult r =
    r
