module BBlur exposing (main)

-- R2 #3: a DOM event fired synchronously while a frame's patch runs. The focused input has a blur handler with stopPropagation (a
-- synchronous draw); a click hides it, and the next frame's patch removes it. Chrome then blurs it inside removeChild (the script's
-- blurOnRemove emulates that in jsdom), so the program is entered again in the middle of its draw. Later clicks add lines, so a DOM
-- that no longer matches the program's current view shows.

import Browser
import Html exposing (..)
import Html.Attributes exposing (id)
import Html.Events exposing (onClick, stopPropagationOn)
import Json.Decode as D


type Msg
    = Hide
    | Blurred
    | Tick


type alias Model =
    { show : Bool, log : List String }


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( { show = True, log = [] }, Cmd.none )
        , update =
            \msg m ->
                case msg of
                    Hide -> ( { m | show = False, log = "hide" :: m.log }, Cmd.none )
                    Blurred -> ( { m | log = "blur" :: m.log }, Cmd.none )
                    Tick -> ( { m | log = "tick" :: m.log }, Cmd.none )
        , view = view
        , subscriptions = \_ -> Sub.none
        }


view : Model -> Html Msg
view m =
    div []
        ([ button [ id "b", onClick Hide ] [ text "hide" ] ]
            ++ (if m.show then
                    [ input [ id "f", stopPropagationOn "blur" (D.succeed ( Blurred, True )) ] [] ]

                else
                    []
               )
            ++ [ ul [] (List.map (\s -> li [] [ text s ]) (List.reverse m.log))
               , button [ id "t", onClick Tick ] [ text "tick" ]
               ]
        )
