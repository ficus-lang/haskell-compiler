module Main exposing (main)

import Browser
import Html exposing (Html, button, div, input, text)
import Html.Attributes exposing (id, value)
import Html.Events exposing (onClick)
import Html.Lazy exposing (lazy, lazy2)


type alias Inner =
    { on : Bool, k : Int, name : String }


type alias Outer =
    { inner : Inner, x : Float, pair : ( Int, String ) }


type alias Model =
    { one : { s : String }, mixed : Inner, tuple : ( String, Int ), outer : Outer, n : Int }


init =
    { one = { s = "" }, mixed = { on = True, k = 3, name = "" }, tuple = ( "", 4 ), outer = { inner = { on = False, k = 7, name = "" }, x = 0 / 0, pair = ( 1, "" ) }, n = 0 }


poly : String -> (a -> Html msg) -> a -> Html msg
poly name draw x =
    div [ id name ] [ lazy draw x ]


view : Model -> Html ()
view m =
    div []
        [ poly "one" drawOne m.one
        , div [ id "mixed" ] [ lazy drawInner m.mixed ]
        , div [ id "tuple" ] [ lazy drawTuple m.tuple ]
        , div [ id "outer" ] [ lazy drawOuter m.outer ]
        , poly "polyouter" drawOuter m.outer
        , div [ id "two" ] [ lazy2 drawTwo m.mixed m.outer ]
        , lazy drawCount { name = "n", sign = { x = zero m.n, even = modBy 2 m.n == 0 }, k = m.n // 2 }
        , button [ onClick () ] [ text (String.fromInt m.n) ]
        ]


zero n =
    if modBy 2 n == 0 then
        0

    else
        0 * -1


drawCount a =
    text (a.name ++ String.fromInt a.k ++ String.fromFloat (1 / a.sign.x))


drawOne a =
    input [ value a.s ] []


drawTuple ( s, _ ) =
    input [ value s ] []


drawTwo a b =
    input [ value (a.name ++ b.inner.name) ] []


drawInner a =
    input [ value a.name ] []


drawOuter a =
    input [ value (a.inner.name ++ Tuple.second a.pair) ] []


main =
    Browser.sandbox { init = init, update = \_ m -> { m | n = m.n + 1 }, view = view }
