module Main exposing (main)

-- INTEG-14: a constant that reads a value whose body calls a recursive function. The estimate of R2c-small 1 unfolded `grow` 50 deep,
-- at nine calls in every level (the compiler took all memory); now only builders are unfolded, and what another function returns
-- counts as 1 KB: `twice (twice ..)` of such a string is refused. (H22-3: `line` must be a value the compile time evaluator leaves
-- alone, or its exact size is known; hence a case mapping outside ASCII.)
-- LIFT author/project:Main.pick
-- REFUSE author/project:Main.long size over


type Tree
    = Leaf
    | Node Int (List Tree)


grow : Int -> Tree
grow n =
    if n <= 0 then
        Leaf

    else
        Node n [ grow (n - 1), grow (n - 2), grow (n - 3), grow (n - 4), grow (n - 5), grow (n - 6), grow (n - 7), grow (n - 8), grow (n - 9) ]


table : Tree
table =
    Node 0 [ grow 5, grow 4, grow 3 ]


type alias Entry =
    { name : String, tree : Maybe Tree }


entry : String -> Tree -> Entry
entry name tree =
    { name = name, tree = Just tree }


pick : Int -> Entry
pick n =
    if n > 2 then
        entry "table" table

    else
        { name = "none", tree = Nothing }


count : Tree -> Int
count tree =
    case tree of
        Leaf ->
            1

        Node n trees ->
            n + List.sum (List.map count trees)


repeat : Int -> String -> String
repeat n s =
    if n <= 0 then
        ""

    else
        s ++ repeat (n - 1) s


line : String
line =
    repeat 20 (String.left 2 (String.toLower "AB\u{00C9}"))


twice : String -> String
twice s =
    s ++ s


long : Int -> String
long n =
    if n > 100 then
        twice (twice (twice (twice (twice (twice (twice line))))))

    else
        line


out : List String
out =
    [ Debug.toString (List.map (\n -> ( (pick n).name, Maybe.map count (pick n).tree )) [ 1, 2, 3 ])
    , long 3
    , String.fromInt (String.length (long 101))
    ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        List.map (Debug.log "out") out
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
