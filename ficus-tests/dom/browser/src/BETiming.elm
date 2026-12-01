port module BETiming exposing (main)

-- DOM-c: draw timing with effects: a timer subscription, input events with stopPropagation (Elm draws at once, a pending frame
-- turns into an extra request), clicks whose update sends a port value and a Task message, events between frames. No event falls
-- on a tick instant: drive.mjs orders an interval before later timers while the shim re-arms one setTimeout, so a tie runs in
-- another order (a page has no tie rule for user input either).

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Task
import Time


port tell : String -> Cmd msg


type Msg
    = Tick Time.Posix
    | Type String
    | Click
    | Later Int


type alias Model =
    { ticks : Int, txt : String, clicks : Int, later : Int }


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( Model 0 "" 0 0, Cmd.none )
        , update = update
        , view = view
        , subscriptions = \m -> if m.ticks < 12 then Time.every 30 Tick else Sub.none
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Tick _ -> ( { m | ticks = m.ticks + 1 }, Cmd.none )
        Type s -> ( { m | txt = String.reverse s }, tell s )
        Click -> ( { m | clicks = m.clicks + 1 }, Cmd.batch [ tell "click", Task.perform Later (Task.succeed m.clicks) ] )
        Later k -> ( { m | later = m.later + k + 1 }, tell ("later " ++ String.fromInt k) )


view : Model -> Html Msg
view m =
    div []
        [ input [ id "i", onInput Type, value m.txt ] []
        , button [ id "b", onClick Click ] [ text (String.fromInt m.clicks) ]
        , span [] [ text (String.fromInt m.ticks ++ " " ++ String.fromInt m.later) ]
        ]
