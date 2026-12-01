module BKeyed exposing (main)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Keyed as Keyed
import Time


type Msg
    = Tick Time.Posix


main : Program () Int Msg
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = view
        , subscriptions = \n -> if n < 16 then Time.every 100 Tick else Sub.none
        }


pick : Int -> List a -> a -> a
pick n xs d =
    case List.drop (modBy (Basics.max 1 (List.length xs)) n) xs of
        x :: _ -> x
        [] -> d

-- keyed children: every branch of _VirtualDom_diffKeyedKids (match, swap, insert, remove, remove+insert, the rest), moves with
-- sub-patches, duplicate keys, end inserts, empty <-> full



view : Int -> Html Msg
view n =
    div []
        [ Keyed.node "ul" [] (List.map item (pick n orders []))
        , Keyed.node "ol" [ class "dup" ] (List.map item (pick n dups []))
        ]


item : String -> ( String, Html Msg )
item k =
    ( k, li [ class ("k" ++ k) ] [ text k, span [] [ text (String.reverse k) ] ] )


orders : List (List String)
orders =
    [ [ "a", "b", "c", "d", "e" ]
    , [ "b", "a", "c", "d", "e" ]
    , [ "x", "b", "a", "c", "d", "e" ]
    , [ "b", "a", "c", "d", "e" ]
    , [ "y", "a", "c", "d", "e" ]
    , [ "e", "d", "c", "a", "y" ]
    , [ "c", "a", "y", "e", "d", "f", "g" ]
    , []
    , [ "a", "b", "c" ]
    , [ "p", "q", "r", "s" ]
    , [ "s", "p", "q", "r" ]
    , [ "q", "r", "s", "p" ]
    , [ "p", "x", "q", "y", "r", "z", "s" ]
    , [ "z", "y", "x" ]
    , [ "a" ]
    , [ "b", "a" ]
    , [ "a", "b", "c", "d", "e", "f", "g", "h" ]
    ]


dups : List (List String)
dups =
    [ [ "a", "a", "b" ], [ "b", "a", "a" ], [ "a", "b", "a", "b" ], [ "b", "b" ], [ "a", "a", "a" ], [] ]
