module BEBasic exposing (main)

-- DOM-c: the four handler kinds on one page: clicks (bubbling to an outer handler), input, keydown, a checkbox, a form submit
-- (preventDefault), stopPropagation on and off, Custom (both flags from the event), a link with preventDefault

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Json.Decode as D


type Msg
    = Inc
    | Dec
    | SetName String
    | Key Int
    | Toggle Bool
    | Submit
    | Outer
    | Inner String


type alias Model =
    { n : Int, name : String, on : Bool, log : List String }


main : Program () Model Msg
main =
    Browser.sandbox { init = Model 0 "" False [], update = update, view = view }


update : Msg -> Model -> Model
update msg m =
    let
        say s = { m | log = s :: m.log }
    in
    case msg of
        Inc -> say "inc" |> (\x -> { x | n = x.n + 1 })
        Dec -> say "dec" |> (\x -> { x | n = x.n - 1 })
        SetName s -> say ("name " ++ s) |> (\x -> { x | name = String.toUpper s })
        Key k -> say ("key " ++ String.fromInt k)
        Toggle b -> say (if b then "on" else "off") |> (\x -> { x | on = b })
        Submit -> say "submit"
        Outer -> say "outer"
        Inner s -> say ("inner " ++ s)


view : Model -> Html Msg
view m =
    div [ onClick Outer, id "outer" ]
        [ button [ id "inc", onClick Inc ] [ text "+" ]
        , button [ id "dec", onClick Dec ] [ text "-" ]
        , span [ id "n" ] [ text (String.fromInt m.n) ]
        , input [ id "name", onInput SetName, value m.name ] []
        , input [ id "key", on "keydown" (D.map Key keyCode) ] []
        , input [ id "cb", type_ "checkbox", onCheck Toggle, checked m.on ] []
        , Html.form [ id "f", onSubmit Submit ] [ button [ id "sb" ] [ text "go" ] ]
        , div [ id "stop", stopPropagationOn "click" (D.succeed ( Inner "stop", True )) ] [ text "stop" ]
        , div [ id "nostop", stopPropagationOn "click" (D.succeed ( Inner "nostop", False )) ] [ text "nostop" ]
        , div
            [ id "custom"
            , custom "click" (D.map (\x -> { message = Inner ("custom " ++ String.fromInt x), stopPropagation = x > 5, preventDefault = x /= 3 }) (D.field "detail" D.int))
            ]
            [ text "custom" ]
        , a [ href "#x", id "link", preventDefaultOn "click" (D.succeed ( Inner "link", True )) ] [ text "link" ]
        , ul [] (List.map (\s -> li [] [ text s ]) (List.take 14 m.log))
        ]
