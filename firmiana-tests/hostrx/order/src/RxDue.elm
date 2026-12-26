port module RxDue exposing (main)

-- GUI-R4f (firmiana-tests/hostrx/order_cases.py): two 10 ms timers due at the same instant; the first starts 20000 tasks (more than one
-- budget slice), the second reads the clock. Elm runs both at 10 (every timer due at one instant runs in it); natively the tick is
-- cut by the budget, and before R4f the second timer waited for the next tick (the host's setTimeout(0): 11).

import Browser
import Html exposing (text)
import Process
import Task
import Time


port out : String -> Cmd msg


type Msg
    = Start Time.Posix
    | Heavy
    | Step Int
    | Light Time.Posix


type alias Model =
    { t0 : Int, left : Int, sum : Int }


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( { t0 = 0, left = 0, sum = 0 }, Task.perform Start Time.now )
        , update = update
        , view = \m -> text (String.fromInt m.sum)
        , subscriptions = \_ -> Sub.none
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Start t ->
            ( { m | t0 = Time.posixToMillis t }
            , Cmd.batch [ Task.perform (\_ -> Heavy) (Process.sleep 10), Task.perform Light (Process.sleep 10 |> Task.andThen (\_ -> Time.now)) ]
            )

        Heavy ->
            ( { m | left = 20000 }, Cmd.batch (List.map (\i -> Task.perform Step (Task.succeed i)) (List.range 1 20000)) )

        Step i ->
            let
                s =
                    modBy 1000003 (m.sum * 31 + i)
            in
            ( { m | left = m.left - 1, sum = s }, if m.left == 1 then out ("steps done " ++ String.fromInt s) else Cmd.none )

        Light t ->
            ( m, out ("light at " ++ String.fromInt (Time.posixToMillis t - m.t0)) )
