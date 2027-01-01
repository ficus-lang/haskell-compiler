module Main exposing (main)

import Browser
import Html exposing (Html, button, div, text)
import Html.Events exposing (onClick)
import Html.Lazy exposing (lazy)


{- REV-5, finding 2: a polymorphic view is one function for every record in a box, so its argument can have another shape than the last
   time. Each step has another shape than the one before (a bigger record first, a smaller first, a nested record of another size) with the
   same values where both have a field: the view is always drawn again, which the log shows. -}


view : a -> Html Int
view _ =
    let
        _ =
            Debug.log "drawn" ()
    in
    text "x"


shown : Int -> Html Int
shown n =
    case modBy 6 n of
        0 ->
            lazy view { inner = { x = 0, y = 0, z = 0 } }

        1 ->
            lazy view { inner = { x = 0 } }

        2 ->
            lazy view { inner = { x = 0, y = 0, z = 0 } }

        3 ->
            lazy view { inner = { x = 0, deep = { k = 0, l = 0, m = 0 } } }

        4 ->
            lazy view { inner = { x = 0, deep = { k = 0 } } }

        _ ->
            lazy view { inner = { x = 0, deep = { k = 0, l = 0, m = 0 } } }


main : Program () Int Int
main =
    Browser.sandbox
        { init = 0
        , update = \m n -> n + m
        , view = \n -> div [] [ button [ onClick 1 ] [ text (String.fromInt n) ], shown n ]
        }
