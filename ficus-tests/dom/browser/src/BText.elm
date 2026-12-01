module BText exposing (main)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Time


type Msg
    = Tick Time.Posix


main : Program () Int Msg
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = view
        , subscriptions = \n -> if n < 9 then Time.every 100 Tick else Sub.none
        }


pick : Int -> List a -> a -> a
pick n xs d =
    case List.drop (modBy (Basics.max 1 (List.length xs)) n) xs of
        x :: _ -> x
        [] -> d

-- text patches: changes, empty text, unicode, text <-> element (redraw)


view : Int -> Html Msg
view n =
    div [ class "t" ]
        [ text (pick n [ "one", "", "two", "δοκιμή €", "<&>\"", "a\u{00A0}b", "😀 x", "", "last" ] "")
        , if modBy 2 n == 0 then text ("even " ++ String.fromInt n) else b [] [ text ("odd " ++ String.fromInt n) ]
        , span [] [ text (String.repeat (modBy 4 n) "ab") ]
        ]
