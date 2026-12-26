module FDecode exposing (main)

{-| WEB-file: File.decoder in event handlers (Elm's `value instanceof File`): a list of files from target.files, a file kept
as a Json.Value and decoded later, a failing decoder (Expecting a FILE) inside oneOf and as an error text, and a read of a decoded file.
-}

import Browser
import Common exposing (describe, say)
import File exposing (File)
import Html exposing (div, input)
import Html.Attributes exposing (id, multiple, type_)
import Html.Events exposing (on)
import Json.Decode as D
import Json.Encode as E
import Task


type alias Model =
    { files : List File, events : Int }


type Msg
    = Picked (List File) String
    | Kept D.Value
    | Text String
    | Again String


main : Program String Model Msg
main =
    Browser.element { init = \_ -> ( { files = [], events = 0 }, Cmd.none ), update = update, view = view, subscriptions = \_ -> Sub.none }


view : Model -> Html.Html Msg
view model =
    div []
        [ input
            [ id "pick1"
            , type_ "file"
            , multiple True
            , on "change"
                (D.map2 Picked
                    (D.at [ "target", "files" ] (D.list File.decoder))
                    (D.oneOf [ D.field "target" File.decoder |> D.map (\_ -> "target is a file"), D.succeed "target is not a file" ])
                )
            ]
            []
        , input [ id "pick2", type_ "file", on "change" (D.map Kept (D.at [ "target", "files" ] (D.index 0 D.value))) ] []
        , Html.text (String.fromInt model.events)
        ]


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Picked files note ->
            ( { model | files = files ++ model.files, events = model.events + 1 }
            , Cmd.batch
                (say ("picked " ++ String.fromInt (List.length files) ++ ", " ++ note)
                    :: List.map (\f -> say ("  " ++ describe f)) files
                )
            )

        Kept v ->
            case D.decodeValue File.decoder v of
                Ok f ->
                    ( { model | files = f :: model.files, events = model.events + 1 }
                    , Cmd.batch
                        [ say ("kept " ++ describe f)
                        , say ("same as a picked one: " ++ Debug.toString (List.member f model.files))
                        , say ("not a file: " ++ (case D.decodeValue File.decoder (E.string "x") of
                                                    Ok _ -> "ok?"
                                                    Err e -> D.errorToString e))
                        , Task.perform Text (File.toString f)
                        ]
                    )

                Err e ->
                    ( model, say ("kept: " ++ D.errorToString e) )

        Text s ->
            ( model
            , Cmd.batch
                [ say ("text: " ++ s)
                , case List.reverse model.files of
                    first :: _ ->
                        Task.perform Again (File.toString first)

                    [] ->
                        say "no files"
                ]
            )

        Again s ->
            ( { model | files = [] }, Cmd.batch [ say ("first again: " ++ s), say "done" ] )
