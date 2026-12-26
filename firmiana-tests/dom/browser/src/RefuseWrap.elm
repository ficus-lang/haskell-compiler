module RefuseWrap exposing (main)

-- DOM-c: main reaches Browser.element through a function that chooses with an `if`: a compile error naming the function and the forms
-- (a function that only calls it compiles since COMPAT-a)

import Browser
import Html exposing (..)
import Html.Events exposing (onClick)


app : { init : () -> ( Int, Cmd Int ), view : Int -> Html Int, update : Int -> Int -> ( Int, Cmd Int ), subscriptions : Int -> Sub Int } -> Program () Int Int
app impl =
    if impl.view 0 == text "" then
        Browser.element impl

    else
        Browser.element { impl | init = impl.init }


main : Program () Int Int
main =
    app { init = \_ -> ( 0, Cmd.none ), view = \n -> button [ onClick 1 ] [ text (String.fromInt n) ], update = \d n -> ( n + d, Cmd.none ), subscriptions = \_ -> Sub.none }
