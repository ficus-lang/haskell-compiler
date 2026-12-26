module BBig exposing (main)

-- a keyed list of 300 rows, shuffled by an LCG for 30 frames, with rows whose content changes

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Keyed as Keyed
import Time


type Msg
    = Tick Time.Posix


type alias Model =
    { n : Int, seed : Int, rows : List Int }


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( { n = 0, seed = 42, rows = List.range 1 300 }, Cmd.none )
        , update = \_ m -> ( step m, Cmd.none )
        , view = view
        , subscriptions = \m -> if m.n < 30 then Time.every 50 Tick else Sub.none
        }


lcg : Int -> Int
lcg s =
    modBy 2147483647 (s * 48271)


step : Model -> Model
step m =
    let
        s1 = lcg m.seed
        s2 = lcg s1
        len = List.length m.rows
        i = modBy len (s1 // 7)
        j = modBy len (s2 // 7)
        rows =
            case modBy 4 m.n of
                0 -> List.reverse m.rows
                1 -> List.drop i m.rows ++ List.take i m.rows
                2 -> List.filter (\r -> modBy 7 (r + m.n) /= 0) m.rows ++ List.range (1000 + m.n * 10) (1005 + m.n * 10)
                _ -> List.take j m.rows ++ List.drop (j + 3) m.rows
    in
    { n = m.n + 1, seed = s2, rows = if List.isEmpty rows then List.range 1 50 else rows }


view : Model -> Html Msg
view m =
    table []
        [ Keyed.node "tbody" [] (List.map (row m.n) m.rows) ]


row : Int -> Int -> ( String, Html Msg )
row n r =
    ( String.fromInt r
    , tr [ classList [ ( "odd", modBy 2 r == 1 ), ( "hot", modBy 5 (r + n) == 0 ) ] ]
        [ td [] [ text (String.fromInt r) ], td [] [ text (if modBy 3 (r + n) == 0 then "*" else "") ] ]
    )
