module ORemove exposing (main)

-- an extension removes one item of a list; items are mapped (Html.map) and keep their handlers

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)


type Msg
    = Inc
    | Pick Int


main : Program () ( Int, Int ) Msg
main =
    Browser.sandbox { init = ( 0, 0 ), update = update, view = view }


update : Msg -> ( Int, Int ) -> ( Int, Int )
update msg ( n, picked ) =
    case msg of
        Inc ->
            ( n + 1, picked )

        Pick i ->
            ( n, i )


view : ( Int, Int ) -> Html Msg
view ( n, picked ) =
    div []
        [ ul [ id "list" ] (List.map (\i -> Html.map Pick (item n i)) (List.range 1 4))
        , p [ id "picked" ] [ text ("picked " ++ String.fromInt picked) ]
        , button [ id "b", onClick Inc ] [ text "+" ]
        ]


item : Int -> Int -> Html Int
item n i =
    li [ id ("i" ++ String.fromInt i) ] [ text (String.fromInt i ++ ":" ++ String.fromInt n), button [ onClick i ] [ text "pick" ] ]
