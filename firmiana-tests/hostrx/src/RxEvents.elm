port module RxEvents exposing (main)

-- R4a (runtime/fmn_host.h): a Browser.element for the native reactor's differential test (firmiana-tests/hostrx/run.py): element
-- handlers of the four kinds (the decode's bits and ticket), an input's value, two Browser.Events subscriptions on one event type
-- (their misses park the manager once: async dom_more), a chain of three timers, ports both ways, and a long batch of tasks (many steps: WASM-yield
-- slices, and decodes served at the yield checks).

import Browser
import Browser.Events as E
import Html exposing (..)
import Html.Attributes exposing (id, value)
import Html.Events exposing (custom, on, onClick, onInput, preventDefaultOn, stopPropagationOn)
import Json.Decode as D
import Process
import Task


port report : String -> Cmd msg


port poke : (Int -> msg) -> Sub msg


type Msg
    = Inc
    | Stopped
    | Prevented
    | Custom Int
    | Typed String
    | Key String
    | Repeat Bool
    | Tick
    | Poke Int
    | Work
    | Step Int


type alias Model =
    { n : Int, text : String, keys : List String, ticks : Int, steps : Int }


main : Program Int Model Msg
main =
    Browser.element
        { init = \f -> ( { n = f, text = "", keys = [], ticks = 0, steps = 0 }, Cmd.batch [ report "init", later ] )
        , update = update
        , view = view
        , subscriptions = subscriptions
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Inc ->
            done { model | n = model.n + 1 } "inc"

        Stopped ->
            done { model | n = model.n + 10 } "stopped"

        Prevented ->
            done { model | n = model.n + 100 } "prevented"

        Custom k ->
            done { model | n = model.n + k } ("custom " ++ String.fromInt k)

        Typed s ->
            done { model | text = s } ("typed " ++ s)

        Key k ->
            done { model | keys = k :: model.keys } ("key " ++ k)

        Repeat r ->
            done { model | keys = (if r then "R" else "r") :: model.keys } "repeat"

        Tick ->
            let
                ( m, c ) =
                    done { model | ticks = model.ticks + 1 } "tick"
            in
            ( m, if m.ticks < 3 then Cmd.batch [ c, later ] else c )

        Poke k ->
            done { model | n = model.n * k } ("poke " ++ String.fromInt k)

        Work ->
            ( model, Cmd.batch (List.map (\i -> Task.perform Step (Task.succeed i)) (List.range 1 300)) )

        Step i ->
            if i == 300 then
                done { model | steps = model.steps + 1 } ("steps " ++ String.fromInt (model.steps + 1))

            else
                ( { model | steps = model.steps + 1 }, Cmd.none )


later : Cmd Msg
later =
    Task.perform (\_ -> Tick) (Process.sleep 100)


done : Model -> String -> ( Model, Cmd Msg )
done model what =
    ( model, report (what ++ " n=" ++ String.fromInt model.n ++ " keys=" ++ String.join "," model.keys) )


subscriptions : Model -> Sub Msg
subscriptions _ =
    Sub.batch
        [ E.onKeyDown (D.map Key (D.field "key" D.string))
        , E.onKeyDown (D.map Repeat (D.field "repeat" D.bool))
        , poke Poke
        ]


view : Model -> Html Msg
view model =
    div []
        [ button [ id "inc", onClick Inc ] [ text (String.fromInt model.n) ]
        , button [ id "stop", stopPropagationOn "click" (D.succeed ( Stopped, True )) ] [ text "s" ]
        , button [ id "prev", preventDefaultOn "click" (D.succeed ( Prevented, True )) ] [ text "p" ]
        , button [ id "cus", custom "click" (D.map (\k -> { message = Custom k, stopPropagation = k > 5, preventDefault = k > 1 }) (D.field "detail" D.int)) ] [ text "c" ]
        , input [ id "in", onInput Typed, value model.text ] []
        , button [ id "work", onClick Work ] [ text (String.fromInt model.steps) ]
        , text (String.join "," model.keys)
        ]
