module Main exposing (main)

import Browser
import Counter
import Html exposing (Html, button, div, text)
import Html.Events exposing (onClick)
import Shapes


type Msg
    = Increment
    | Decrement


main : Program () Int Msg
main =
    Browser.sandbox { init = 0, update = update, view = view }


update : Msg -> Int -> Int
update msg count =
    case msg of
        Increment ->
            Counter.step 1 count

        Decrement ->
            Counter.step -1 count


view : Int -> Html Msg
view count =
    div []
        [ button [ onClick Decrement ] [ text "-" ]
        , div [] [ text (Counter.describe count) ]
        , button [ onClick Increment ] [ text "+" ]
        , div [] [ text (Shapes.summary count) ]
        ]



-- TYPE ERROR: uncomment me
-- broken = Counter.step "one" 0
