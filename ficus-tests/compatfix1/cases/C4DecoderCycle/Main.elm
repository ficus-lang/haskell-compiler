module Main exposing (main)

import Bytes.Decode as D
import Bytes.Encode as E
import Html exposing (text)


type Tree
    = Empty
    | Leaf Int
    | Node Tree Tree


treeDecoder : D.Decoder Tree
treeDecoder =
    D.unsignedInt8 |> D.andThen tagDispatch


nestedDecoder : D.Decoder Tree
nestedDecoder =
    treeDecoder


tagDispatch : Int -> D.Decoder Tree
tagDispatch tag =
    case tag of
        0 ->
            D.succeed Empty

        1 ->
            D.map Leaf D.unsignedInt8

        2 ->
            D.map2 Node nestedDecoder nestedDecoder

        _ ->
            D.fail


main =
    let
        bytes =
            E.encode (E.sequence (List.map E.unsignedInt8 [ 2, 1, 4, 2, 0, 1, 9 ]))

        _ =
            Debug.log "decoded" (D.decode treeDecoder bytes)
    in
    text "done"
