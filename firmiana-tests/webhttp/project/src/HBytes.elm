module HBytes exposing (main)

-- WEB-http: expectBytes with a decoder, a decoder that fails (BadBody "unexpected bytes"), expectBytesResponse, an empty body,
-- a large body, and bytes on a bad status

import Bytes exposing (Bytes)
import Bytes.Decode as D
import Common exposing (Msg(..), line, run)
import Http


main =
    run steps []


sumOf : Int -> D.Decoder Int
sumOf n =
    D.loop ( n, 0 ) (\( k, acc ) -> if k == 0 then D.succeed (D.Done acc) else D.map (\b -> D.Loop ( k - 1, acc + b )) D.unsignedInt8)


whole : D.Decoder ( Int, Int )
whole =
    D.unsignedInt32 Bytes.BE |> D.andThen (\n -> D.map (\s -> ( n, s )) (sumOf n))


steps base _ =
    [ Http.get { url = base ++ "/bytes", expect = Http.expectBytes (line "bytes") whole }
    , Http.get { url = base ++ "/bytes", expect = Http.expectBytes (line "bytes too short") (D.bytes 100000) }
    , Http.get { url = base ++ "/bytes", expect = Http.expectBytesResponse (line "bytes response") (\r -> okOnly (Ok (Common.showResponse (\b -> String.fromInt (Bytes.width b)) r))) }
    , Http.get { url = base ++ "/status/204", expect = Http.expectBytesResponse (line "empty response") (\r -> okOnly (Ok (Common.showResponse (\b -> String.fromInt (Bytes.width b)) r))) }
    , Http.get { url = base ++ "/big", expect = Http.expectBytesResponse (line "big response") (\r -> okOnly (Ok (Common.showResponse (\b -> String.fromInt (Bytes.width b) ++ " " ++ Debug.toString (D.decode (sumOf (Bytes.width b)) b)) r))) }
    , Http.get { url = base ++ "/status/500", expect = Http.expectBytes (line "bytes 500") whole }
    , Http.get { url = base ++ "/utf8", expect = Http.expectBytesResponse (line "utf8 as bytes") (\r -> okOnly (Ok (Common.showResponse (\b -> Debug.toString (D.decode (D.string (Bytes.width b)) b)) r))) }
    ]


okOnly : Result () String -> Result () String
okOnly r =
    r
