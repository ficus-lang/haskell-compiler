module OTranslate exposing (main)

-- a translator replaces the text nodes of #msg and .note with <font><font>translation</font></font> (Google Translate)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)
import Html.Lazy


main : Program () Int ()
main =
    Browser.sandbox { init = 0, update = \_ m -> m + 1, view = view }


view : Int -> Html ()
view n =
    div [ id "app" ]
        [ p [ id "msg" ] [ text ("Count is " ++ String.fromInt n) ]
        , Html.Lazy.lazy viewNote (n // 2)
        , button [ id "b", onClick () ] [ text "more" ]
        ]


viewNote : Int -> Html ()
viewNote k =
    p [ class "note" ] [ text "half: ", b [] [ text (String.fromInt k) ] ]
