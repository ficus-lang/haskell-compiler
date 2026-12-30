module Main exposing (main)

import Array exposing (Array)
import Dict exposing (Dict)
import Html


type Table
    = Small (Dict Int Int)
    | Large Big


type Big
    = Big (Array (List ( Int, Int )))


insert : Int -> Int -> Table -> ( Table, Maybe Int )
insert prefix position ptable =
    case ptable of
        Small dict ->
            case Dict.get prefix dict of
                Nothing ->
                    ( Small (Dict.insert prefix position dict), Nothing )

                Just oldValue ->
                    ( Small (Dict.insert prefix position dict), Just oldValue )

        Large (Big array) ->
            let
                index =
                    prefix // 256
            in
            case Array.get index array of
                Nothing ->
                    ( ptable, Nothing )

                Just positions ->
                    insertInList index array (modBy 256 prefix) position positions []


insertInList i array p2 position remaining accum =
    case remaining of
        [] ->
            let
                newPositions =
                    ( p2, position ) :: accum
            in
            ( Large (Big (Array.set i newPositions array)), Nothing )

        (( key, oldValue ) as current) :: rest ->
            if (key - p2) == 0 then
                let
                    newPositions =
                        accum ++ (( key, position ) :: rest)
                in
                ( Large (Big (Array.set i newPositions array)), Just oldValue )

            else
                insertInList i array p2 position rest (current :: accum)


step ( k, v ) ( table, olds ) =
    let
        ( t, old ) =
            insert k v table
    in
    ( t, Maybe.withDefault -1 old :: olds )


run table =
    List.foldl step ( table, [] ) [ ( 1, 10 ), ( 258, 20 ), ( 1, 30 ), ( 257, 5 ), ( 258, 40 ), ( 99999, 1 ), ( 1, 50 ) ]
        |> Tuple.second
        |> List.map String.fromInt
        |> String.join ","


type Rows
    = Few Int
    | Many (Array (List Int))


push i t =
    case t of
        Few _ ->
            t

        Many array ->
            case Array.get i array of
                Nothing ->
                    t

                Just ps ->
                    Many (Array.set i (i :: ps) array)


remove i t =
    case t of
        Few _ ->
            t

        Many array ->
            case Array.get i array of
                Nothing ->
                    t

                Just ps ->
                    removeIn i array ps []


removeIn i array ps acc =
    case ps of
        [] ->
            Many (Array.set i acc array)

        p :: rest ->
            if p == i then
                Many (Array.set i (acc ++ rest) array)

            else
                removeIn i array rest (p :: acc)


back i t =
    case t of
        Few _ ->
            t

        Many array ->
            case Array.get i array of
                Nothing ->
                    t

                Just ps ->
                    Many (Array.set i ps array)


rows t =
    case t of
        Few n ->
            String.fromInt n

        Many array ->
            String.join ";" (List.map (List.map String.fromInt >> String.join ",") (Array.toList array))


main =
    Html.text
        (String.join " "
            ([ run (Small Dict.empty), run (Large (Big (Array.repeat 16 []))) ]
                ++ List.concatMap (\f -> List.map (\i -> rows (f i (Many (Array.repeat 3 [ 1, 2 ])))) [ 0, 1, 2, 5 ]) [ push, remove, back ]
            )
        )
