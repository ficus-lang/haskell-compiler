module HPost exposing (main)

-- WEB-http: bodies as the server sees them (/echo: method, Content-Type, chosen headers, the body or the multipart parts): empty,
-- string with and without a mime type, JSON, bytes, multipart with string and bytes parts; other methods; riskyRequest

import Bytes.Encode as E
import Common exposing (Msg(..), line, run)
import Http
import Json.Encode as J


main =
    run steps []


req method body label base =
    Http.request { method = method, headers = [], url = base ++ "/echo", body = body, expect = Http.expectString (line label), timeout = Nothing, tracker = Nothing }


bytes =
    E.encode (E.sequence (List.map E.unsignedInt8 [ 0, 1, 2, 127, 128, 200, 255 ]))


steps base _ =
    [ req "POST" Http.emptyBody "empty" base
    , req "POST" (Http.stringBody "text/plain" "plain text é") "string" base
    , req "POST" (Http.stringBody "" "no mime") "string no mime" base
    , req "PUT" (Http.jsonBody (J.object [ ( "a", J.int 1 ), ( "b", J.list J.string [ "x", "y" ] ) ])) "json" base
    , req "POST" (Http.bytesBody "application/octet-stream" bytes) "bytes" base
    , req "POST" (Http.bytesBody "" bytes) "bytes no mime" base
    , req "POST" (Http.multipartBody [ Http.stringPart "name" "value ü", Http.bytesPart "blob" "image/png" bytes, Http.stringPart "name" "second" ]) "multipart" base
    , req "DELETE" Http.emptyBody "delete" base
    , req "PATCH" (Http.stringBody "application/x-www-form-urlencoded" "a=1&b=2") "patch" base
    , Http.post { url = base ++ "/echo", body = Http.stringBody "text/csv" "1,2", expect = Http.expectString (line "post") }
    , Http.riskyRequest { method = "POST", headers = [ Http.header "X-A" "risky" ], url = base ++ "/echo", body = Http.stringBody "text/plain" "r", expect = Http.expectString (line "risky"), timeout = Nothing, tracker = Nothing }
    ]
