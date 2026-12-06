module BEReuse exposing (main)

-- FIX-r2d (R2-fable F1, reviews/R2-fable.md on review/r2-fable): clicks b, x, x, q in one task (the script's "burst") with
-- FIC_WASM_YIELD_STEPS=1. b queues work, so the x and q sends are held; the first held x draws and releases the chain ids of the
-- Html.map nodes (new closures per view), and the next draw reuses them. The held q send must still go through GotQ: Elm prints
-- start,done,x,x,q L7 (the bug applied GotP: "p L").

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Json.Decode as D
import Task


type PMsg
    = PClick String


type QMsg
    = QClick Int


type Msg
    = Start
    | Done
    | X
    | GotP String PMsg
    | GotQ String QMsg


type alias Model =
    { log : List String, n : Int }


main : Program () Model Msg
main =
    Browser.element { init = \_ -> ( { log = [], n = 0 }, Cmd.none ), update = update, view = view, subscriptions = \_ -> Sub.none }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Start ->
            ( { m | log = "start" :: m.log }, Task.perform (\_ -> Done) (Task.succeed ()) )

        Done ->
            ( { m | log = "done" :: m.log }, Cmd.none )

        X ->
            ( { m | log = "x" :: m.log, n = m.n + 1 }, Cmd.none )

        GotP l (PClick s) ->
            ( { m | log = ("p " ++ l ++ s) :: m.log }, Cmd.none )

        GotQ l (QClick k) ->
            ( { m | log = ("q " ++ l ++ String.fromInt k) :: m.log }, Cmd.none )


view : Model -> Html Msg
view m =
    div []
        [ button [ id "b", onClick Start ] [ text "b" ]
        , button [ id "x", stopPropagationOn "click" (D.succeed ( X, True )) ] [ text (String.fromInt m.n) ]
        , Html.map (GotP (String.left 1 "L")) (button [ id "p", onClick (PClick "s") ] [ text "p" ])
        , Html.map (GotQ (String.left 1 "L")) (button [ id "q", onClick (QClick 7) ] [ text "q" ])
        , p [ id "log" ] [ text (String.join "," (List.reverse m.log)) ]
        ]
