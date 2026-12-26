module BEMap exposing (main)

-- DOM-c: Html.map taggers with messages of every class (custom type, Int, String, record, function, Bool), nested maps, a
-- tagger patch (the same structure, another function), Html.Attributes.map, and handlers replaced (same kind: the listener
-- stays), removed, and changed in kind (the listener is replaced)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Json.Decode as D


type Child
    = CInc
    | CSet Int


type Msg
    = Left Child
    | Right Child
    | Count Int
    | Named String
    | Rec { a : Int, b : String }
    | Flag Bool
    | Noop


type alias Model =
    { l : Int, r : Int, flip : Bool, n : Int, log : List String }


main : Program () Model Msg
main =
    Browser.sandbox { init = Model 0 0 False 0 [], update = update, view = view }


update : Msg -> Model -> Model
update msg m =
    let
        say s x = { x | log = s :: x.log }
    in
    case msg of
        Left c -> say "left" { m | l = child c m.l, flip = not m.flip }
        Right c -> say "right" { m | r = child c m.r, flip = not m.flip }
        Count k -> say ("count " ++ String.fromInt k) { m | n = m.n + k }
        Named s -> say ("named " ++ s) m
        Rec r -> say ("rec " ++ String.fromInt r.a ++ r.b) m
        Flag b -> say (if b then "flag T" else "flag F") m
        Noop -> say "noop" m


child : Child -> Int -> Int
child c x =
    case c of
        CInc -> x + 1
        CSet k -> k


viewChild : String -> Int -> Html Child
viewChild p x =
    span [ id p ]
        [ button [ id (p ++ "inc"), onClick CInc ] [ text (String.fromInt x) ]
        , button [ id (p ++ "set"), onClick (CSet (x * 10)) ] [ text "set" ]
        ]


view : Model -> Html Msg
view m =
    div []
        [ Html.map Left (viewChild "l" m.l)
        , Html.map Right (Html.map identity (viewChild "r" m.r))
        , Html.map (if m.flip then Left else Right) (viewChild "f" 0)
        , Html.map Count (button [ id "cnt", onClick 5 ] [ text "5" ])
        , Html.map Named (input [ id "nm", onInput identity ] [])
        , Html.map Rec (button [ id "rec", onClick { a = m.n, b = "x" } ] [ text "rec" ])
        , Html.map (\f -> Count (f 3)) (button [ id "fn", onClick ((+) m.n) ] [ text "fn" ])
        , Html.map Flag (Html.map not (button [ id "bool", onClick True ] [ text "bool" ]))
        , button [ id "am", Html.Attributes.map Count (Html.Attributes.map (\x -> x * 2) (onClick 7)) ] [ text "am" ]
        , button [ id "amstop", Html.Attributes.map Named (stopPropagationOn "click" (D.succeed ( "s", True ))) ] [ text "amstop" ]
        , button (id "repl" :: (if m.n > 12 then [] else [ onClick (Count m.n) ])) [ text "repl" ]
        , button [ id "kind", if m.flip then onClick Noop else stopPropagationOn "click" (D.succeed ( Named "kind", True )) ] [ text "kind" ]
        , ul [] (List.map (\s -> li [] [ text s ]) (List.take 16 m.log))
        ]
