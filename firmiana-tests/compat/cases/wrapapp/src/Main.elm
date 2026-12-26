module Main exposing (main)

-- COMPAT-a A: Browser.application and Browser.document behind a wrapper, as elm-spa-example's Api.application and GraphicSVG's.

import Browser
import Browser.Navigation as Nav
import Html exposing (a, button, div, text)
import Html.Attributes exposing (href, id)
import Html.Events exposing (onClick)
import Url exposing (Url)


type Msg
    = Request Browser.UrlRequest
    | Changed Url
    | Press


type alias Model =
    { key : Nav.Key, path : String, n : Int }


application :
    String
    ->
        { step : Int -> Int
        , title : Int -> String
        }
    -> Program () Model Msg
application prefix config =
    let
        init _ url key =
            ( Model key (prefix ++ url.path) 0, Cmd.none )

        step =
            config.step
    in
    Browser.application
        { init = init
        , onUrlChange = Changed
        , onUrlRequest = Request
        , subscriptions = \_ -> Sub.none
        , update =
            \msg model ->
                case msg of
                    Request (Browser.Internal url) ->
                        ( model, Nav.pushUrl model.key (Url.toString url) )

                    Request (Browser.External _) ->
                        ( model, Cmd.none )

                    Changed url ->
                        ( { model | path = prefix ++ url.path }, Cmd.none )

                    Press ->
                        ( { model | n = step model.n }, Cmd.none )
        , view =
            \model ->
                { title = config.title model.n
                , body =
                    [ div [] [ text model.path ]
                    , a [ id "in", href "/inside" ] [ text "in" ]
                    , button [ id "b", onClick Press ] [ text (String.fromInt model.n) ]
                    ]
                }
        }


main : Program () Model Msg
main =
    application "at " { step = \n -> n + 7, title = \n -> "t" ++ String.fromInt n }
