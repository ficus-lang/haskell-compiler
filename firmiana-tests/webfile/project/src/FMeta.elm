module FMeta exposing (main)

{-| WEB-file: File.Select.file and files (accept, multiple), the metadata (name, mime, size, lastModified as Time.Posix,
Debug.toString, ==), toString, toBytes, toUrl, and a read killed before it ends (its answer is dropped).
-}

import Browser
import Bytes exposing (Bytes)
import Common exposing (describe, hex, say)
import File exposing (File)
import File.Select as Select
import Html exposing (text)
import Process
import Task


type alias Model =
    { files : List File }


type Msg
    = One File
    | Text String
    | Bin Bytes
    | Url String
    | Many File (List File)
    | Killed
    | Done


main : Program String Model Msg
main =
    Browser.element { init = init, update = update, view = \_ -> text "fmeta", subscriptions = \_ -> Sub.none }


init : String -> ( Model, Cmd Msg )
init _ =
    ( { files = [] }, Select.file [ "text/plain", ".md" ] One )


withFirst : Model -> (File -> Cmd Msg) -> Cmd Msg
withFirst model f =
    case model.files of
        file :: _ ->
            f file

        [] ->
            say "no file"


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        One f ->
            ( { files = [ f ] }, Cmd.batch [ say ("one: " ++ describe f), Task.perform Text (File.toString f) ] )

        Text s ->
            ( model, Cmd.batch [ say ("text: " ++ s), withFirst model (\f -> Task.perform Bin (File.toBytes f)) ] )

        Bin b ->
            ( model, Cmd.batch [ say ("bytes: " ++ String.fromInt (Bytes.width b) ++ " [" ++ hex b ++ "]"), withFirst model (\f -> Task.perform Url (File.toUrl f)) ] )

        Url u ->
            ( model, Cmd.batch [ say ("url: " ++ u), Select.files [ "image/png", "image/*" ] Many ] )

        Many f rest ->
            let
                all =
                    f :: rest

                eqs =
                    List.map (\x -> List.map (\y -> if x == y then "1" else "0") all |> String.concat) all
            in
            ( { files = all ++ model.files }
            , Cmd.batch
                [ say ("many: " ++ String.fromInt (List.length all))
                , Cmd.batch (List.map (\x -> say ("  " ++ describe x)) all)
                , say ("eq: " ++ String.join " " eqs ++ " member " ++ Debug.toString (List.member f model.files))
                , say ("list: " ++ Debug.toString all)
                , Process.spawn (File.toString f) |> Task.andThen Process.kill |> Task.perform (\_ -> Killed)
                ]
            )

        Killed ->
            ( model, Cmd.batch [ say "killed", Process.sleep 100 |> Task.perform (\_ -> Done) ] )

        Done ->
            ( { files = [] }, say "done" )
