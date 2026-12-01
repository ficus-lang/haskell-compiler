module BFacts exposing (main)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events
import Json.Decode
import Json.Encode
import Time


type Msg
    = Tick Time.Posix


main : Program () Int Msg
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = view
        , subscriptions = \n -> if n < 9 then Time.every 100 Tick else Sub.none
        }


pick : Int -> List a -> a -> a
pick n xs d =
    case List.drop (modBy (Basics.max 1 (List.length xs)) n) xs of
        x :: _ -> x
        [] -> d

-- facts: attributes, class merging, styles, properties (string, bool, number, null, list, removed), namespaced attributes, events


view : Int -> Html Msg
view n =
    div []
        [ div (pick n factSets []) [ text "x" ]
        , input (pick n inputFacts []) []
        , input [ type_ "checkbox", checked (modBy 2 n == 0) ] []
        , div [ style "color" (pick n [ "red", "blue" ] ""), style "margin" (if n > 4 then "1px" else ""), style (if n > 2 then "padding" else "border") "2px" ] []
        , div (if modBy 3 n == 0 then [ property "innerHTML" (Json.Encode.string "<b>no</b>") ] else []) []
        ]


factSets : List (List (Attribute Msg))
factSets =
    [ [ class "a" ]
    , [ class "a", class "b", id "i1" ]
    , [ id "i2", title "t", attribute "data-x" "1" ]
    , [ attribute "data-x" "2", hidden True ]
    , [ hidden False, attribute "aria-label" "l", property "tabIndex" (Json.Encode.int 3) ]
    , [ property "tabIndex" (Json.Encode.int 4), property "lang" (Json.Encode.string "fr") ]
    , [ property "lang" (Json.Encode.null), Html.Events.onClick (Tick (Time.millisToPosix 0)) ]
    , [ Html.Events.stopPropagationOn "click" (Json.Decode.succeed ( Tick (Time.millisToPosix 0), True )), class "c" ]
    , []
    , [ attribute "class" "p", class "q", attribute "class" "r" ]
    ]


inputFacts : List (List (Attribute Msg))
inputFacts =
    [ [ value "v1" ], [ value "v1", placeholder "p" ], [ value "v2", type_ "text" ], [ type_ "hidden", value "h" ], [] ]
