module K4Vector exposing (main)

{-| The golden of src/K4Vector.fic: the same program over Array and List.
-}

import Array exposing (Array)


size : Int
size =
    1000


show : String -> a -> ()
show name value =
    let
        _ =
            Debug.log name value
    in
    ()


add : Int -> Int -> Int
add x acc =
    x + acc


sub : Int -> Int -> Int
sub x acc =
    acc - x


folds : Bool -> Array Int -> ( Int, Int )
folds c v =
    let
        f =
            if c then
                add

            else
                sub
    in
    ( Array.foldl f 0 v, Array.foldr f 7 v )


inner : Bool -> Array Int -> Int
inner c v =
    let
        f =
            if c then
                \x acc -> acc - x

            else
                \x acc -> x + acc

        work =
            \k -> Array.foldl f k v
    in
    work 1 + work 2


maps : Int -> Array Int -> Int
maps k v =
    let
        g =
            if k > 3 then
                \x -> x + k

            else
                \x -> x * k
    in
    Array.foldl add 0 (Array.map g v)


records : Bool -> Array Int -> { sum : Int, count : Int }
records c v =
    let
        step =
            if c then
                \x r -> { sum = r.sum - x, count = r.count + 1 }

            else
                \x r -> { sum = r.sum + x, count = r.count + 1 }
    in
    Array.foldl step { sum = 0, count = 0 } v


iterLet : Bool -> Int -> Int
iterLet c n =
    let
        g =
            if c then
                \x -> x * 3

            else
                \x -> x + 11
    in
    List.range 1 n |> List.map g |> List.foldl add 0


iterFold : Bool -> Int -> Int
iterFold c n =
    let
        f =
            if c then
                add

            else
                sub
    in
    List.range 1 n |> List.filter (\x -> modBy 3 x == 0) |> List.foldl f 5


iterDirect : Bool -> Int -> Int
iterDirect c n =
    List.range 1 n
        |> List.map
            (if c then
                \x -> x * x

             else
                \x -> 0 - x
            )
        |> List.foldl add 0


results : Array Int -> List ()
results v =
    [ show "folds" ( folds True v, folds False v )
    , show "inner" ( inner True v, inner False v )
    , show "maps" ( maps 2 v, maps 9 v )
    , show "records" ( records True v, records False v )
    , show "iterLet" ( iterLet True size, iterLet False size )
    , show "iterFold" ( iterFold True size, iterFold False size )
    , show "iterDirect" ( iterDirect True size, iterDirect False size )
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (results (Array.initialize size (\i -> i * 7 + 1))), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
