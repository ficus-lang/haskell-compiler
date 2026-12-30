module Main exposing (main)

import Dict exposing (Dict)
import Html
import Json.Encode as E
import Json.Decode as D exposing (..)


main =
    Html.text (String.join " " (List.map (decodeString (map2 (++) all (loop |> map List.length |> map (\_ -> []))) >> show) documents))


documents =
    [ "{}"
    , """{"data": {"id": "1", "type": "a", "links": {"self": "/a/1", "none": null}, "relationships": {"b": {"data": {"id": "2", "type": "b"}}}}}"""
    , """{"data": [{"id": "1", "type": "a"}, {"id": "3", "type": "a", "relationships": {"b": {"data": [{"id": "2", "type": "b"}, {"id": "4", "type": "b"}]}}}], "included": [{"id": "2", "type": "b", "attributes": {"n": 1}}]}"""
    , """{"data": [{"id": 1}]}"""
    ]


show r =
    case r of
        Ok l ->
            "[" ++ String.join ", " (List.map one l) ++ "]"

        Err _ ->
            "err"


one (Res i) =
    Maybe.withDefault "?" i.id ++ i.type_ ++ String.fromInt (List.length i.included) ++ String.join "" (Dict.values i.links) ++ String.join "" (List.map relation (Dict.toList i.rels)) ++ E.encode 0 i.attrs


relation ( name, r ) =
    name
        ++ (case r.data of
                No ->
                    "-"

                One d ->
                    d.type_ ++ d.id

                Many l ->
                    String.join "+" (List.map .id l)
           )


{-| a constant of a recursive type with one field: the value of a decoder that is compared
-}
type Rose
    = Rose (List Rose)


loop =
    map (\x -> x ++ []) (succeed [ Rose [], Rose [ Rose [] ] ])


andMap =
    map2 (|>)


type alias Info =
    { included : List Res, id : Maybe String, links : Dict String String, type_ : String, rels : Dict String Rel, attrs : Value }


type Res
    = Res Info


type Many
    = No
    | One Rd
    | Many (List Rd)


type alias Rd =
    { id : String, type_ : String }


type alias Rel =
    { data : Many, links : Dict String String }


links =
    oneOf [ field "links" (keyValuePairs (maybe string) |> map (List.filterMap (\( k, v ) -> ( k, v ) |> Tuple.second |> Maybe.map (\nv -> ( k, nv ))) >> Dict.fromList)), succeed Dict.empty ]


info : List Res -> Decoder Info
info included =
    succeed (Info included)
        |> andMap (field "id" string |> map Just)
        |> andMap links
        |> andMap (field "type" string)
        |> andMap (oneOf [ field "relationships" (dict rel), succeed Dict.empty ])
        |> andMap (oneOf [ field "attributes" value, succeed (E.object []) ])


rel =
    succeed Rel
        |> andMap (oneOf [ field "data" many, succeed No ])
        |> andMap links


many =
    oneOf [ rd |> map One, list rd |> map Many, succeed No ]


rd =
    succeed Rd |> andMap (field "id" string) |> andMap (field "type" string)


inc =
    oneOf [ info [] |> map (\i -> [ i ]), list (info []) ] |> map (List.map Res)


all =
    map2 (++) (oneOf [ field "included" inc, succeed [] ]) (oneOf [ field "data" inc, succeed [] ])
