port module BEDecode exposing (main)

-- DOM-c: decoders on the event through the snapshot: at, field chains on the target, andThen, oneOf (a missing field first),
-- map3, keyValuePairs on a host object (dataset) and on plain data (a CustomEvent's detail), list, index, Decode.value of plain
-- data sent through a port, two event kinds on one element, a decoder that fails (nothing happens)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (..)
import Json.Decode as D
import Json.Encode as E


port out : E.Value -> Cmd msg


type Msg
    = Got String
    | Val D.Value


main : Program () (List String) Msg
main =
    Browser.element
        { init = \_ -> ( [], Cmd.none )
        , update = \msg m -> case msg of
            Got s -> ( s :: m, Cmd.none )
            Val v -> ( "val" :: m, out v )
        , view = view
        , subscriptions = \_ -> Sub.none
        }


str : List String -> D.Decoder String
str p =
    D.at p D.string


view : List String -> Html Msg
view m =
    div []
        [ input [ id "t", on "input" (D.map (\s -> Got ("t " ++ s)) (str [ "target", "value" ])) ] []
        , input [ id "c", type_ "checkbox", on "change" (D.field "target" (D.field "checked" D.bool) |> D.map (\b -> Got (if b then "T" else "F"))) ] []
        , div [ id "kv", attribute "data-x" "1", attribute "data-long-name" "2", on "click" (D.at [ "currentTarget", "dataset" ] (D.keyValuePairs D.string) |> D.map (\l -> Got (String.join ";" (List.map (\( k, v ) -> k ++ "=" ++ v) l)))) ] [ text "kv" ]
        , div [ id "dkv", on "click" (D.field "detail" (D.keyValuePairs D.int) |> D.map (\l -> Got (String.join ";" (List.map (\( k, v ) -> k ++ "=" ++ String.fromInt v) l)))) ] [ text "dkv" ]
        , div [ id "val", on "click" (D.field "detail" D.value |> D.map Val) ] [ text "val" ]
        , div
            [ id "and"
            , on "keydown"
                (D.field "key" D.string
                    |> D.andThen (\k -> if k == "Enter" then D.succeed (Got "enter") else D.field "keyCode" D.int |> D.map (\c -> Got ("code " ++ String.fromInt c ++ " " ++ k)))
                )
            , onClick (Got "and click")
            ]
            [ text "and" ]
        , div [ id "one", on "click" (D.oneOf [ D.map Got (D.field "nope" D.string), D.map Got (D.at [ "detail", "x" ] D.string), D.succeed (Got "fallback") ]) ] [ text "one" ]
        , div [ id "m3", on "click" (D.map3 (\a b c -> Got (String.fromInt a ++ "," ++ String.fromInt b ++ "," ++ c)) (D.field "clientX" D.int) (D.field "clientY" D.int) (D.field "type" D.string)) ] [ text "m3" ]
        , span [ id "tag", on "click" (D.map Got (str [ "target", "tagName" ])) ] [ text "tag" ]
        , div [ id "list", on "click" (D.field "detail" (D.list D.int) |> D.map (\l -> Got (String.join "," (List.map String.fromInt l)))) ] [ text "list" ]
        , div [ id "idx", on "click" (D.map Got (D.field "detail" (D.index 1 D.string))) ] [ text "idx" ]
        , div [ id "fail", on "click" (D.map Got (D.field "detail" D.string)) ] [ text "fail" ]
        , div [ id "deep", on "click" (D.map (\i -> Got (String.fromInt i)) (D.at [ "detail", "a", "b" ] D.int)) ] [ text "deep" ]
        , ul [] (List.map (\s -> li [] [ text s ]) (List.take 20 m))
        ]
