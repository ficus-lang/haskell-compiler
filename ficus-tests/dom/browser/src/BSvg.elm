module BSvg exposing (main)

-- SVG: attributes and namespaced attributes added, changed and removed; children appended and removed; viewBox case kept

import Browser
import Html exposing (Html, div)
import Svg exposing (..)
import Svg.Attributes exposing (..)
import Time
import VirtualDom


type Msg
    = Tick Time.Posix


main : Program () Int Msg
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = view
        , subscriptions = \n -> if n < 8 then Time.every 100 Tick else Sub.none
        }


view : Int -> Html Msg
view n =
    div []
        [ svg [ viewBox ("0 0 " ++ String.fromInt (10 + n) ++ " 10"), width "100" ]
            (List.map (\i -> circle [ cx (String.fromInt (i * 3)), r (String.fromInt (modBy 3 (i + n) + 1)), fill (if modBy 2 (i + n) == 0 then "red" else "blue") ] []) (List.range 0 (modBy 5 n)))
        , svg []
            [ Svg.use
                (if modBy 3 n == 0 then [] else [ xlinkHref ("#s" ++ String.fromInt (modBy 2 n)), VirtualDom.attributeNS "http://www.w3.org/XML/1998/namespace" "xml:lang" "en" ])
                []
            , Svg.text_ [ x "1", y (String.fromInt n) ] [ Svg.text ("t" ++ String.fromInt n) ]
            ]
        ]
