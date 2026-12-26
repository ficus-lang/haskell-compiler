port module RxTiming exposing (main)

-- GUI-R4f2 (firmiana-tests/hostrx/order_cases.py): gui-host BETiming reduced to its button (the order cases have one handler): a click's
-- update sends a port value and a Task message (Task.succeed), a 30 ms tick runs meanwhile. In Elm the Task's message is processed
-- in the click's task, but its port value waits for the port manager's sleep 0, a later task: R4f's catch-up of due timers must not
-- run that inside the click's call.

import Browser
import Html exposing (button, div, text)
import Html.Attributes exposing (id)
import Html.Events exposing (onClick)
import Task
import Time


port tell : String -> Cmd msg


type Msg
    = Tick Time.Posix
    | Click
    | Later Int


type alias Model =
    { ticks : Int, clicks : Int, later : Int }


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( Model 0 0 0, Cmd.none )
        , update = update
        , view = \m -> div [] [ button [ id "b", onClick Click ] [ text (String.fromInt m.clicks) ], text (String.fromInt m.ticks ++ " " ++ String.fromInt m.later) ]
        , subscriptions = \m -> if m.ticks < 12 then Time.every 30 Tick else Sub.none
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Tick _ ->
            ( { m | ticks = m.ticks + 1 }, Cmd.none )

        Click ->
            ( { m | clicks = m.clicks + 1 }, Cmd.batch [ tell "click", Task.perform Later (Task.succeed m.clicks) ] )

        Later k ->
            ( { m | later = m.later + k + 1 }, tell ("later " ++ String.fromInt k) )
