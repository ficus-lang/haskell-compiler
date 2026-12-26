module RxApp exposing (main)

-- R4a + R6 (runtime/fmn_host.h): a Browser.application for the native reactor's differential test (firmiana-tests/hostrx/run.py): the
-- start location, pushUrl and replaceUrl with relative references (resolved natively), history steps answered by url_change, links
-- (url_request), and the title.

import Browser
import Browser.Navigation as Nav
import Html exposing (..)
import Html.Attributes exposing (href, id)
import Html.Events exposing (onClick)
import Url


type Msg
    = Push String
    | Replace String
    | Back
    | Changed Url.Url
    | Requested Browser.UrlRequest


type alias Model =
    { key : Nav.Key, url : String, log : List String }


main : Program () Model Msg
main =
    Browser.application
        { init = \_ url key -> ( { key = key, url = Url.toString url, log = [ "init " ++ Url.toString url ] }, Cmd.none )
        , update = update
        , view = view
        , subscriptions = \_ -> Sub.none
        , onUrlChange = Changed
        , onUrlRequest = Requested
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Push u ->
            ( model, Nav.pushUrl model.key u )

        Replace u ->
            ( model, Nav.replaceUrl model.key u )

        Back ->
            ( model, Nav.back model.key 1 )

        Changed url ->
            ( { model | url = Url.toString url, log = ("changed " ++ Url.toString url) :: model.log }, Cmd.none )

        Requested (Browser.Internal url) ->
            ( { model | log = ("internal " ++ Url.toString url) :: model.log }, Nav.pushUrl model.key (Url.toString url) )

        Requested (Browser.External s) ->
            ( { model | log = ("external " ++ s) :: model.log }, Cmd.none )


view : Model -> Browser.Document Msg
view model =
    { title = model.url
    , body =
        [ button [ id "p1", onClick (Push "/a/b?x=1") ] [ text "p1" ]
        , button [ id "p2", onClick (Push "c/./d/../e") ] [ text "p2" ]
        , button [ id "r1", onClick (Replace "../f#frag") ] [ text "r1" ]
        , button [ id "r2", onClick (Replace "?only=q") ] [ text "r2" ]
        , button [ id "bk", onClick Back ] [ text "bk" ]
        , a [ id "ln", href "/link/x" ] [ text "ln" ]
        , div [] (List.map (\l -> div [] [ text l ]) (List.reverse model.log))
        ]
    }
