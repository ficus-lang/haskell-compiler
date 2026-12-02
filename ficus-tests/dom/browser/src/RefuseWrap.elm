module RefuseWrap exposing (main)

-- DOM-c: main reaches Browser.element through a function of the program: a compile error naming the function and the forms

import Browser
import Html exposing (..)
import Html.Events exposing (onClick)


app : { init : () -> ( Int, Cmd Int ), view : Int -> Html Int, update : Int -> Int -> ( Int, Cmd Int ), subscriptions : Int -> Sub Int } -> Program () Int Int
app impl =
    Browser.element impl


main : Program () Int Int
main =
    app { init = \_ -> ( 0, Cmd.none ), view = \n -> button [ onClick 1 ] [ text (String.fromInt n) ], update = \d n -> ( n + d, Cmd.none ), subscriptions = \_ -> Sub.none }
