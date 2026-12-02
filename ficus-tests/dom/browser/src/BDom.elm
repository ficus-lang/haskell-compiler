module BDom exposing (main)

-- DOM-d: Browser.Dom: focus, blur, getViewport, getViewportOf, setViewport, setViewportOf, getElement, each answered in the next
-- animation frame in request order (Elm's withNode / withWindow), NotFound for every call that takes an id, focus and blur events
-- of the element, a chain of two calls (the second a frame later), calls from init and from clicks.

import Browser
import Browser.Dom as Dom
import Html exposing (..)
import Html.Attributes exposing (id, style)
import Html.Events exposing (onBlur, onClick, onFocus)
import Task


type Msg
    = Got String
    | Go
    | Focused
    | Blurred


main : Program () (List String) Msg
main =
    Browser.element
        { init = \_ -> ( [], Cmd.batch [ unit "focus a" (Dom.focus "a"), unit "focus nope" (Dom.focus "nope"), vp "viewport" (Task.mapError never Dom.getViewport) ] )
        , update = update
        , view = view
        , subscriptions = \_ -> Sub.none
        }


never : Never -> Dom.Error
never n =
    Basics.never n


update : Msg -> List String -> ( List String, Cmd Msg )
update msg m =
    case msg of
        Got s -> ( s :: m, Cmd.none )
        Focused -> ( "onFocus" :: m, Cmd.none )
        Blurred -> ( "onBlur" :: m, Cmd.none )
        Go ->
            ( "go" :: m
            , Cmd.batch
                [ unit "blur a" (Dom.blur "a")
                , unit "blur zz" (Dom.blur "zz")
                , vp "viewportOf box" (Dom.getViewportOf "box")
                , vp "viewportOf none" (Dom.getViewportOf "none")
                , unit "setViewport" (Task.mapError never (Dom.setViewport 10 20))
                , unit "setViewportOf box" (Dom.setViewportOf "box" 5 6)
                , unit "setViewportOf none" (Dom.setViewportOf "none" 1 1)
                , el "element box" (Dom.getElement "box")
                , el "element none" (Dom.getElement "none")
                , unit "focus then element" (Dom.focus "a" |> Task.andThen (\_ -> Task.map (\_ -> ()) (Dom.getElement "a")))
                ]
            )


result : String -> (a -> String) -> Task.Task Dom.Error a -> Cmd Msg
result name show task =
    Task.attempt
        (\r ->
            case r of
                Ok v -> Got (name ++ ": " ++ show v)
                Err (Dom.NotFound i) -> Got (name ++ ": not found " ++ i)
        )
        task


unit : String -> Task.Task Dom.Error () -> Cmd Msg
unit name =
    result name (\_ -> "ok")


vp : String -> Task.Task Dom.Error Dom.Viewport -> Cmd Msg
vp name =
    result name (\v -> String.join " " (List.map String.fromFloat [ v.scene.width, v.scene.height, v.viewport.x, v.viewport.y, v.viewport.width, v.viewport.height ]))


el : String -> Task.Task Dom.Error Dom.Element -> Cmd Msg
el name =
    result name (\e -> String.join " " (List.map String.fromFloat [ e.element.x, e.element.y, e.element.width, e.element.height, e.scene.width ]))


view : List String -> Html Msg
view m =
    div []
        [ input [ id "a", onFocus Focused, onBlur Blurred ] []
        , button [ id "go", onClick Go ] [ text "go" ]
        , div [ id "box", style "overflow" "scroll" ] [ text "box" ]
        , ul [] (List.map (\s -> li [] [ text s ]) (List.reverse m))
        ]
