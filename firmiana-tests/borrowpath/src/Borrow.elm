module Borrow exposing (main)

-- PERF-borrow: functions that look a value up and return a part of it (the path rule lets them borrow), called with a field of a record that
-- dies with the call, a part of a cell that dies with it, a shared and an unshared value; and functions that take a value apart
-- and build a new one, which own it as before.

import Dict exposing (Dict)
import Platform


type alias Model =
    { table : Dict Int (List Int), names : Dict String String, size : Int }


type Tree
    = Leaf
    | Node Tree Int (List String) Tree


type Even
    = NoEven
    | Even (List Int) Odd


type Odd
    = NoOdd
    | Odd String Even


make : Int -> Model
make n =
    { table = List.foldl (\i -> Dict.insert i [ i, i + 1 ]) Dict.empty (List.range 1 n)
    , names = List.foldl (\i -> Dict.insert (String.fromInt i) ("n" ++ String.fromInt i)) Dict.empty (List.range 1 n)
    , size = n
    }



-- the model dies at the call: its field is lent, the model is dropped after it


lastLook : Int -> Model -> Maybe (List Int)
lastLook key model =
    Dict.get key model.table


eitherLook : Int -> Model -> ( Maybe (List Int), Maybe String )
eitherLook key model =
    ( Dict.get key model.table, Dict.get (String.fromInt key) model.names )


grow : Int -> Tree -> Tree
grow k tree =
    case tree of
        Leaf ->
            Node Leaf k [ "k", String.fromInt k ] Leaf

        Node l x s r ->
            if k < x then
                Node (grow k l) x s r

            else
                Node l x s (grow k r)


find : Int -> Tree -> List String
find k tree =
    case tree of
        Leaf ->
            [ "none" ]

        Node l x s r ->
            if k == x then
                s

            else if k < x then
                find k l

            else
                find k r



-- a part of the tree is lent: both children, then one of them again


lookBoth : Int -> Tree -> List String
lookBoth k tree =
    case tree of
        Leaf ->
            []

        Node l _ s r ->
            find k l ++ find k r ++ s



-- a group of two, each with a path that returns a part


evenAt : Int -> Even -> List Int
evenAt n e =
    case e of
        NoEven ->
            [ n ]

        Even xs rest ->
            if n <= 0 then
                xs

            else
                oddAt (n - 1) rest


oddAt : Int -> Odd -> List Int
oddAt n o =
    case o of
        NoOdd ->
            [ -n ]

        Odd s rest ->
            if n <= 0 then
                [ String.length s ]

            else
                evenAt (n - 1) rest


evens : Int -> Even
evens n =
    if n <= 0 then
        NoEven

    else
        Even [ n, n * n ] (Odd (String.repeat n "o") (evens (n - 1)))



-- one path returns the rest, another returns an element with it


from : (Int -> Bool) -> List (List Int) -> List (List Int)
from ok xss =
    case xss of
        [] ->
            []

        xs :: rest ->
            if ok (List.length xs) then
                xs :: [ List.take 1 xs ]

            else
                from ok rest


loop : Int -> Int -> Model -> Int
loop i acc model =
    if i <= 0 then
        acc

    else
        loop (i - 1) (acc + List.sum (Maybe.withDefault [ 0 ] (Dict.get i model.table)) + model.size) model


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    model =
                        make 60

                    tree =
                        List.foldl grow Leaf [ 8, 3, 11, 5, 1, 9, 20, 4 ]

                    _ =
                        Debug.log "last" ( lastLook 7 (make 20), lastLook 70 (make 20), eitherLook 5 (make 9) )

                    _ =
                        Debug.log "shared" ( loop 70 0 model, lastLook 3 model, Dict.member 4 model.table )

                    _ =
                        Debug.log "tree" [ find 5 tree, find 6 tree, lookBoth 4 tree, lookBoth 20 (grow 2 tree) ]

                    _ =
                        Debug.log "group" (List.map (\n -> evenAt n (evens 5)) (List.range 0 12))

                    _ =
                        Debug.log "from" ( from (\n -> n > 2) [ [ 1 ], [ 2, 3 ], [ 4, 5, 6 ], [ 7 ] ], from (\n -> n > 5) [ [ 1 ] ] )

                    _ =
                        Debug.log "kept" ( Dict.size (Dict.insert 100 [] model.table), Dict.get 60 model.table, Dict.get 100 model.table )
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
