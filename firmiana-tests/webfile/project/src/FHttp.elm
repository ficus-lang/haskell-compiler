module FHttp exposing (main)

{-| WEB-file: Http.fileBody and Http.filePart (with string and bytes parts) of a selected file, as the test server sees them
(firmiana-tests/webhttp/server.mjs /echo). The flags: the server's URL.
-}

import Browser
import Bytes.Encode as BE
import Common exposing (describe, say)
import File exposing (File)
import File.Select as Select
import Html exposing (text)
import Http


type alias Model =
    { base : String, file : Maybe File }


type Msg
    = Picked File
    | Echo String (Result Http.Error String)


main : Program String Model Msg
main =
    Browser.element { init = \base -> ( { base = base, file = Nothing }, Select.file [] Picked ), update = update, view = \_ -> text "fhttp", subscriptions = \_ -> Sub.none }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case ( msg, model.file ) of
        ( Picked f, _ ) ->
            ( { model | file = Just f }
            , Cmd.batch
                [ say ("picked " ++ describe f)
                , Http.post { url = model.base ++ "/echo", body = Http.fileBody f, expect = Http.expectString (Echo "fileBody") }
                ]
            )

        ( Echo "fileBody" r, Just f ) ->
            ( model
            , Cmd.batch
                [ say ("fileBody: " ++ Debug.toString r)
                , Http.request
                    { method = "PUT"
                    , headers = []
                    , url = model.base ++ "/echo"
                    , body = Http.multipartBody [ Http.stringPart "a" "1", Http.filePart "f" f, Http.bytesPart "b" "application/x-b" (BE.encode (BE.unsignedInt8 7)) ]
                    , expect = Http.expectString (Echo "filePart")
                    , timeout = Nothing
                    , tracker = Nothing
                    }
                ]
            )

        ( Echo label r, _ ) ->
            ( { model | file = Nothing }, Cmd.batch [ say (label ++ ": " ++ Debug.toString r), say "done" ] )
