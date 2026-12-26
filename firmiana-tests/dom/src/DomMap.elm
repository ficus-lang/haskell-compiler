module DomMap exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick, onInput)


type Inner
    = Clicked
    | Typed String


type Outer
    = Wrap Inner
    | Other Int


inner : Html Inner
inner =
    div [ onClick Clicked, class "inner" ] [ input [ onInput Typed, value "v" ] [], text "inner" ]


main : Html Outer
main =
    div []
        [ Html.map Wrap inner
        , Html.map (\m -> Other 1) (Html.map Wrap inner)
        , Html.map identity (text "mapped text")
        , div [ Html.Attributes.map Wrap (onClick Clicked), Html.Attributes.map Wrap (class "mapped-attr") ] [ text "attrs" ]
        , button [ onClick (Other 2), Html.Events.onDoubleClick (Other 3), id "b" ] [ text "events are not attributes" ]
        ]
