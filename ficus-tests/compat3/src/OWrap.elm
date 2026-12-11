module OWrap exposing (main)

-- an extension wraps an element of the program in an element of its own

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)


main : Program () Int ()
main =
    Browser.sandbox { init = 0, update = \_ m -> m + 1, view = view }


view : Int -> Html ()
view n =
    div []
        [ div [ id "panel" ]
            [ h2 [] [ text "panel" ]
            , div [ id "box", class ("box" ++ String.fromInt n) ] [ text ("box " ++ String.fromInt n) ]
            , p [] [ text "end" ]
            ]
        , button [ id "b", onClick () ] [ text "+" ]
        ]
