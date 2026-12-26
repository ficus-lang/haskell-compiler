module Main exposing (main)

-- Constant data of every shape in function bodies (lists, records with references, tuples, constructors, appended strings), also
-- inside lambdas and lets; equal constants of two functions share one value; scalars are not lifted.
-- LIFT author/project:Main.names
-- LIFT author/project:Main.person
-- LIFT author/project:Main.pairUp
-- LIFT author/project:Main.tree
-- LIFT author/project:Main.greeting
-- LIFT author/project:Main.lambda
-- LIFT author/project:Main.namesAgain
-- NOLIFT author/project:Main.scalar
-- SHARED
-- FEWER
-- MUTATE


type Tree
    = Leaf
    | Node Int (List Tree)


names : Int -> List String
names k =
    if k > 2 then
        [ "ann", "bob", "cy" ]

    else
        []


namesAgain : Int -> List String
namesAgain k =
    if k < 0 then
        []

    else
        [ "ann", "bob", "cy" ]


person : Int -> { name : String, tags : List Int, age : Int }
person k =
    let
        base =
            { name = "dee", tags = [ 1, 2, 3 ], age = 40 }
    in
    { base | age = base.age + k }


pairUp : Int -> ( List Int, String )
pairUp k =
    if modBy 2 k == 0 then
        ( [ 0, 2, 4 ], "even" )

    else
        ( [ 1, 3 ], "odd" )


tree : Int -> Tree
tree k =
    Node k [ Node 1 [ Leaf, Leaf ], Leaf, Node 2 [] ]


greeting : String -> String
greeting who =
    ("hel" ++ "lo, ") ++ who


tagAll : List Int -> List ( Int, List String )
tagAll xs =
    List.map (\x -> ( x, [ "t", "u" ] )) xs


scalar : Int -> Int
scalar k =
    k + (3 * 4)


nested : Int -> List (List Int)
nested k =
    let
        a =
            [ 7, 8 ]

        b =
            [ a, a ]
    in
    [ k ] :: b


loop : Int -> Int -> Int
loop n acc =
    if n <= 0 then
        acc

    else
        loop (n - 1) (acc + List.length (names n) + List.length (person n).tags + List.length (Tuple.first (pairUp n)) + List.length (nested n))


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "names" ( names 3, namesAgain 1 )

                    _ =
                        Debug.log "person" ( person 1, person 2 )

                    _ =
                        Debug.log "pairs" ( pairUp 1, pairUp 2 )

                    _ =
                        Debug.log "tree" (tree 5)

                    _ =
                        Debug.log "greeting" (greeting "eve")

                    _ =
                        Debug.log "tagAll" (tagAll [ 1, 2 ])

                    _ =
                        Debug.log "scalar" (scalar 1)

                    _ =
                        Debug.log "nested" (nested 9)

                    _ =
                        Debug.log "loop" (loop 300 0)
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
