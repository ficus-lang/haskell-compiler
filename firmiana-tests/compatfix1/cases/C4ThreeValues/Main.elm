module Main exposing (main)

import Bytes.Decode as D
import Bytes.Encode as E
import Html exposing (text)


type Tree
    = Leaf Int
    | Node (List Tree)


first : D.Decoder Tree
first =
    second


second : D.Decoder Tree
second =
    D.map identity third


third : D.Decoder Tree
third =
    D.unsignedInt8 |> D.andThen dispatch


dispatch : Int -> D.Decoder Tree
dispatch tag =
    if tag == 0 then
        D.map Leaf D.unsignedInt8

    else
        D.map Node (many tag [])


many : Int -> List Tree -> D.Decoder (List Tree)
many n acc =
    if n <= 0 then
        D.succeed (List.reverse acc)

    else
        first |> D.andThen (\t -> many (n - 1) (t :: acc))


main =
    let
        bytes =
            E.encode (E.sequence (List.map E.unsignedInt8 [ 2, 0, 5, 1, 0, 7 ]))

        _ =
            Debug.log "decoded" (D.decode third bytes)
    in
    text "done"
