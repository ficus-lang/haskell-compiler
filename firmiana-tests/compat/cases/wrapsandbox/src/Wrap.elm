module Wrap exposing (counter)

import Browser
import Html exposing (Html, button, div, text)
import Html.Attributes exposing (id)
import Html.Events exposing (onClick)


type Msg msg
    = Step
    | User msg


counter : String -> { start : model, step : model -> model, show : model -> String } -> Program () ( model, Int ) (Msg ())
counter title app =
    let
        first =
            app.start

        label n =
            title ++ " " ++ String.fromInt n
    in
    inner
        { init = ( Debug.log "start" first, 0 )
        , view =
            \( m, n ) ->
                div []
                    [ button [ id "go", onClick Step ] [ text (label n) ]
                    , text (app.show m)
                    ]
        , update =
            \msg ( m, n ) ->
                case msg of
                    Step ->
                        ( app.step m, n + 1 )

                    User _ ->
                        ( m, n )
        }


inner : { init : model, view : model -> Html msg, update : msg -> model -> model } -> Program () model msg
inner record =
    Browser.sandbox record
