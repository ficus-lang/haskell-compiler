module LazyShape exposing (main)

import Browser
import Html exposing (Html, button, div, text)
import Html.Events exposing (onClick)
import Html.Lazy exposing (lazy)


view : a -> Html Int
view _ =
    text "x"


main : Program () Int Int
main =
    Browser.sandbox
        { init = 0
        , update = \m n -> n + m
        , view =
            \n ->
                div []
                    [ button [ onClick 1 ] [ text (String.fromInt n) ]
                    , if modBy 2 n == 0 then lazy view { inner = { x = n, y = n, z = n } } else lazy view { inner = { x = n } }
                    ]
        }
