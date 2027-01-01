module FieldMixed exposing (main)

-- FIX-FIELDS: field names that are not ASCII beside ASCII ones, fields of different classes (Int, Float, String, List, records, functions):
-- a field at the wrong place is a crash or a program that the C generator refuses.

import Dict exposing (Dict)


type alias Refs =
    { é : List Int, ab : String }


type alias Words =
    { é : Int, zz : String }


type alias Mixed =
    { λ : Float, ab : Int, a中 : String, abc : List String, 𝑥 : Bool, abcd : Dict String Int, ö : Char }


type alias Deep =
    { ß : Words, ok : List Refs, f中 : Int -> Int, fn : Maybe Words }


type Tree
    = Leaf Words
    | Node { ł : Tree, lr : Int, rł : Tree }


show : String -> a -> ()
show label x =
    let
        _ =
            Debug.log label x
    in
    ()


sumTree : Tree -> Int
sumTree t =
    case t of
        Leaf { é, zz } ->
            é + String.length zz

        Node { ł, lr, rł } ->
            sumTree ł * 2 + lr + sumTree rł


loop : Int -> Words -> Words
loop i acc =
    if i <= 0 then
        acc

    else
        loop (i - 1) (Words (acc.é + i) (String.fromInt i ++ acc.zz))


fold : List Int -> Mixed -> Mixed
fold xs m =
    List.foldl (\x r -> { r | ab = r.ab + x, λ = r.λ * 0.5, abc = String.fromInt x :: r.abc }) m xs


checks : Int -> List ()
checks n =
    let
        refs =
            Refs (List.range n 3) (String.fromInt n)

        words =
            Words n

        mixed =
            Mixed 1.5 n "中" [ "a", "b" ] (n == 1) (Dict.fromList [ ( "é", n ), ( "e", 2 ) ]) 'ö'

        deep =
            Deep (words "deep") [ refs, { ab = "x", é = [] } ] (\x -> x + n) (Just (words "fn"))

        tree =
            Node { ł = Leaf (words "left"), lr = n, rł = Node { rł = Leaf (Words 5 ""), lr = 7, ł = Leaf (Words 6 "six") } }
    in
    [ show "refs" refs
    , show "refs fields" ( refs.ab, refs.é )
    , show "refs update" { refs | é = [ 9 ] }
    , show "words" (words "w")
    , show "words map2" (List.map2 Words [ n, 2 ] [ "one", "two" ])
    , show "words accessor" ( List.map .zz (List.map2 Words [ n, 2 ] [ "one", "two" ]), List.map .é [ words "a" ] )
    , show "mixed" mixed
    , show "mixed fields" ( mixed.λ, ( mixed.ab, mixed.a中, mixed.abc ), ( mixed.𝑥, mixed.abcd, mixed.ö ) )
    , show "mixed fold" (fold [ 1, 2, 3 ] mixed)
    , show "mixed equal" ( mixed == fold [] mixed, mixed == { mixed | 𝑥 = n /= 1 } )
    , show "deep" deep
    , show "deep call" ( deep.f中 5, deep.ß.zz, Maybe.map .é deep.fn )
    , show "tree" ( tree, sumTree tree )
    , show "loop" (loop 12 (words "."))
    , show "sorted" (List.sortBy .é (List.map2 Words [ 3, n, 2 ] [ "c", "a", "b" ]))
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (checks (List.length [ () ])), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
