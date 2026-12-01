module BELazy exposing (main)

-- DOM-c: handlers inside keyed children that move, inside Html.Lazy (hits keep the old listeners), a tagger above a lazy node,
-- and a node that switches between Html.map and none at one place (Elm's redraw copies the old elm_event_node_ref)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Html.Keyed
import Html.Lazy


type Msg
    = Pick String
    | Bump
    | Lz Int
    | Inner Int


type alias Model =
    { order : List String, n : Int, lz : Int, log : List String }


main : Program () Model Msg
main =
    Browser.sandbox { init = Model [ "a", "b", "c", "d" ] 0 0 [], update = update, view = view }


update : Msg -> Model -> Model
update msg m =
    let
        say s x = { x | log = s :: x.log }
    in
    case msg of
        Pick k -> say ("pick " ++ k) { m | order = List.filter ((/=) k) m.order ++ [ k ] }
        Bump -> say "bump" { m | n = m.n + 1 }
        Lz x -> say ("lz " ++ String.fromInt x) { m | lz = m.lz + x }
        Inner x -> say ("inner " ++ String.fromInt x) m


viewLz : Int -> Html Msg
viewLz x =
    button [ id "lz", onClick (Lz (x + 1)) ] [ text ("lz" ++ String.fromInt x) ]


viewLz2 : Int -> Int -> Html Msg
viewLz2 x n =
    button [ id "lz2", onClick (Lz (10 * n)) ] [ text ("lz2 " ++ String.fromInt (x + n)) ]


lzInner : Int -> Html Int
lzInner x =
    button [ id "lzi", onClick (x + 100) ] [ text "lzi" ]


view : Model -> Html Msg
view m =
    div []
        [ Html.Keyed.ul [] (List.map (\k -> ( k, li [] [ button [ id ("k" ++ k), onClick (Pick k) ] [ text k ] ] )) m.order)
        , Html.Lazy.lazy viewLz m.lz
        , Html.Lazy.lazy2 viewLz2 m.lz m.n
        , button [ id "bump", onClick Bump ] [ text "bump" ]
        , Html.map Inner (Html.Lazy.lazy lzInner m.lz)
        , if modBy 2 m.n == 0 then
            Html.map Inner (span [ id "sw" ] [ button [ id "swb", onClick 1 ] [ text "sw" ] ])
          else
            span [ id "sw" ] [ button [ id "swb", onClick (Inner 2) ] [ text "sw" ] ]
        , ul [] (List.map (\s -> li [] [ text s ]) (List.take 16 m.log))
        ]
