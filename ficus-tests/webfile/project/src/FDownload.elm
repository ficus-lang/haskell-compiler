module FDownload exposing (main)

{-| WEB-file: File.Download.string (UTF-8 content), bytes, url (same origin: no target; another origin: target _blank, which
stays on Elm's one link node for the downloads after it). The driver prints each click of the link.
-}

import Browser
import Bytes.Encode as BE
import Common exposing (say)
import File.Download as Download
import Html exposing (text)
import Process
import Task


type Msg
    = Step Int


main : Program String () Msg
main =
    Browser.element { init = \_ -> ( (), step 0 ), update = update, view = \_ -> text "fdownload", subscriptions = \_ -> Sub.none }


step : Int -> Cmd Msg
step n =
    Process.sleep 20 |> Task.perform (\_ -> Step n)


update : Msg -> () -> ( (), Cmd Msg )
update (Step n) model =
    case n of
        0 ->
            ( model, Cmd.batch [ say "string", Download.string "notes ü.md" "text/markdown" "# héllo\n€", step 1 ] )

        1 ->
            ( model, Cmd.batch [ say "bytes", Download.bytes "data.bin" "application/octet-stream" (BE.encode (BE.sequence (List.map BE.unsignedInt8 [ 0, 1, 127, 128, 255 ]))), step 2 ] )

        2 ->
            ( model, Cmd.batch [ say "url same origin", Download.url "/files/a.txt", step 3 ] )

        3 ->
            ( model, Cmd.batch [ say "url other origin", Download.url "https://example.com/b.txt", step 4 ] )

        4 ->
            ( model, Cmd.batch [ say "string after", Download.string "after.txt" "" "x", step 5 ] )

        _ ->
            ( model, say "done" )
