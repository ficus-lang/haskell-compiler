port module BGAnim exposing (main)

-- DOM-d: Browser.Events' animation frames: onAnimationFrameDelta and onAnimationFrame together, the view drawn in the same frames
-- (Elm's order: the manager's request before the animator's in steady state), a subscription that stops after some frames (kill of
-- the pending request) and starts again on a timer, a port value per frame.

import Browser
import Browser.Events as E
import Html exposing (..)
import Process
import Task
import Time


port frame : String -> Cmd msg


type Msg
    = Delta Float
    | At Time.Posix
    | Again


type alias Model =
    { deltas : List Float, times : Int, on : Bool, rounds : Int }


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( Model [] 0 True 0, Cmd.none )
        , update = update
        , view = \m -> div [] [ text (String.join "," (List.map String.fromFloat (List.reverse m.deltas))), span [] [ text (String.fromInt m.times) ] ]
        , subscriptions =
            \m ->
                if m.on then
                    Sub.batch [ E.onAnimationFrameDelta Delta, if m.times < 3 then E.onAnimationFrame At else Sub.none ]

                else
                    Sub.none
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Delta d ->
            let
                n = { m | deltas = d :: m.deltas, on = List.length m.deltas < 5 + 3 * m.rounds }
            in
            ( n
            , Cmd.batch
                [ frame ("d " ++ String.fromFloat d)
                , if n.on || m.rounds > 0 then Cmd.none else Task.perform (\_ -> Again) (Process.sleep 100)
                ]
            )

        At t -> ( { m | times = m.times + 1 }, frame ("t " ++ String.fromInt (modBy 100000 (Time.posixToMillis t))) )

        Again -> ( { m | on = True, rounds = m.rounds + 1 }, Cmd.none )
