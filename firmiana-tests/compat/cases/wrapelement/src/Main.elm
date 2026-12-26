module Main exposing (main)

-- COMPAT-a A: Browser.element behind functions, with a pattern parameter, a local function and flags.

import Browser
import Html exposing (button, text)
import Html.Attributes exposing (id)
import Html.Events exposing (onClick)
import Process
import Task


type Msg
    = Tick
    | Add


ticking : ( Int, String ) -> (Int -> Int) -> Program () Int Msg
ticking ( delay, name ) next =
    let
        wait =
            Task.perform (\_ -> Tick) (Process.sleep (toFloat delay))

        show n =
            name ++ ":" ++ String.fromInt n

        update msg n =
            case msg of
                Tick ->
                    ( Debug.log name (next n)
                    , if n < 3 then
                        wait

                      else
                        Cmd.none
                    )

                Add ->
                    ( n + 100, Cmd.none )
    in
    element
        { init = \_ -> ( 0, wait )
        , view = \n -> button [ id "add", onClick Add ] [ text (show n) ]
        , update = update
        , subscriptions = \_ -> Sub.none
        }


element =
    Browser.element


main : Program () Int Msg
main =
    ticking ( 100, "tick" ) (\n -> n + 1)
