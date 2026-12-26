module HGet exposing (main)

-- WEB-http: GET with expectString, expectJson (good and bad JSON), expectWhatever; Cmd.map over a request; a batch of three

import Common exposing (Msg(..), line, run)
import Http
import Json.Decode as D


main =
    run steps []


steps base _ =
    [ Http.get { url = base ++ "/text", expect = Http.expectString (line "text") }
    , Http.get { url = base ++ "/json", expect = Http.expectJson (line "json") (D.field "items" (D.list D.int)) }
    , Http.get { url = base ++ "/json", expect = Http.expectJson (line "json bad decoder") (D.field "nope" D.string) }
    -- not here: expectJson of a text that is not JSON (BadBody quotes JSON.parse's message: V8's in Elm, "Syntax error" in Firmiana)
    , Http.get { url = base ++ "/text", expect = Http.expectWhatever (line "whatever") }
    , Http.get { url = base ++ "/status/404", expect = Http.expectWhatever (line "whatever 404") }
    -- FIX-bom: XMLHttpRequest drops one leading U+FEFF of a text response, a second one stays
    , Http.get { url = base ++ "/bom", expect = Http.expectString (line "bom" << Result.map (\s -> ( String.length s, s ))) }
    , Http.get { url = base ++ "/bom2", expect = Http.expectString (line "bom2" << Result.map (\s -> ( String.length s, s ))) }
    , Cmd.map (\m -> case m of
                        Line s -> Line ("mapped " ++ s)
                        other -> other)
        (Http.get { url = base ++ "/utf8", expect = Http.expectString (line "utf8") })
    , Cmd.batch
        [ Http.get { url = base ++ "/delay/200", expect = Http.expectString (\r -> Do (Common.say ("batch 200: " ++ Debug.toString r))) }
        , Http.get { url = base ++ "/delay/1", expect = Http.expectString (\r -> Do (Common.say ("batch 1: " ++ Debug.toString r))) }
        , Http.get { url = base ++ "/delay/400", expect = Http.expectString (line "batch 400") }
        ]
    ]
