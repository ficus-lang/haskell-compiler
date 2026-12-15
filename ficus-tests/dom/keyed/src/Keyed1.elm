module Keyed1 exposing (Program, page)

-- The page of the smallest KEYED-1 programs, as KFuzz's: a picture of the number of updates drawn twice, by the diff (#live) and
-- from nothing (#fresh, a new key each time). Each program has its own Browser.element (ficus does not look through a helper).

import Html exposing (Html, button, div, text)
import Html.Attributes exposing (id)
import Html.Events exposing (on)
import Html.Keyed as Keyed
import Json.Decode as D


type alias Program =
    Platform.Program { seed : Int, keys : Int } Int ()


page : (Int -> Html ()) -> Int -> Html ()
page picture n =
    Keyed.node "div"
        []
        [ ( "next", button [ id "next", on "next" (D.succeed ()) ] [ text (String.fromInt n) ] )
        , ( "live", div [ id "live" ] [ picture n ] )
        , ( "fresh" ++ String.fromInt n, div [ id "fresh" ] [ picture n ] )
        , ( "log", div [ id "log" ] [] )
        ]
