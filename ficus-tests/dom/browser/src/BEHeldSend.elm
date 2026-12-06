module BEHeldSend exposing (main)

-- FIX-r2c (R2 finding 1, reviews/R2-runtime.md on review/r2): one click reaches three listeners (button, its parent, the outer div), each under a different
-- Html.map. The button's update queues work (a Task), so with FIC_WASM_YIELD_STEPS=1 the two later sends are held by the shim.
-- C keeps one decoded message (fic_vdev_msg): the third decode overwrites the second, and the held send of the second listener
-- applies its tagger chain (GotA) to the outer listener's message (a Msg, not an AMsg).

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Task


type BMsg
    = BClick


type AMsg
    = AClick Int
    | FromB BMsg


type Msg
    = Outer String
    | GotA AMsg
    | Done


main : Program () (List String) Msg
main =
    Browser.element { init = \_ -> ( [], Cmd.none ), update = update, view = view, subscriptions = \_ -> Sub.none }


update : Msg -> List String -> ( List String, Cmd Msg )
update msg log =
    case msg of
        Outer s ->
            ( ("outer " ++ s) :: log, Cmd.none )

        GotA (AClick n) ->
            ( ("a " ++ String.fromInt n) :: log, Cmd.none )

        GotA (FromB BClick) ->
            ( "b" :: log, Task.perform (\_ -> Done) (Task.succeed ()) )

        Done ->
            ( "done" :: log, Cmd.none )


view : List String -> Html Msg
view log =
    div [ id "outer", onClick (Outer "x") ]
        [ Html.map GotA
            (div [ id "mid", onClick (AClick 42) ]
                [ Html.map FromB (button [ id "b", onClick BClick ] [ text "b" ]) ]
            )
        , p [ id "log" ] [ text (String.join "," (List.reverse log)) ]
        ]
