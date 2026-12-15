module Main exposing (main)

-- R2c-small 1 (R2c finding 4): an expression that would build a huge value is refused, whatever the branch that holds it does. `big`
-- never reaches `d8 (d8 (d8 (d8 (d8 "x"))))` (2^40 bytes) for the argument 3; lifted, `fic_init` would have built it. The estimate counts
-- the bytes of strings (literal lengths, through `++` and the builders called) and the cells of lists; the limit is 64 KB.
-- REFUSE author/project:Main.big size over
-- REFUSE author/project:Main.bigList size over
-- REFUSE author/project:Main.bigLet size over
-- LIFT author/project:Main.small
-- LIFT author/project:Main.table


d : String -> String
d s =
    s ++ s


d8 : String -> String
d8 s =
    d (d (d (d (d (d (d (d s)))))))


dl : List Int -> List Int
dl xs =
    xs ++ xs


dl8 : List Int -> List Int
dl8 xs =
    dl (dl (dl (dl (dl (dl (dl (dl xs)))))))


big : Int -> String
big n =
    if n > 100 then
        d8 (d8 (d8 (d8 (d8 "x"))))

    else
        "small"


bigList : Int -> List Int
bigList n =
    if n > 100 then
        dl8 (dl8 (dl8 (dl8 (dl8 [ 1 ]))))

    else
        [ 0 ]


bigLet : Int -> String
bigLet n =
    if n > 100 then
        let
            s =
                d8 (d8 "abc")
        in
        s ++ s ++ s ++ s

    else
        "small"


small : Int -> String
small n =
    if n > 100 then
        d (d (d "abcdef"))

    else
        "small"


table : Int -> List Int
table n =
    if n > 100 then
        [ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20 ]

    else
        []


out : List String
out =
    [ "big " ++ big 3
    , "bigList " ++ Debug.toString (bigList 3)
    , "bigLet " ++ bigLet 3
    , "small " ++ small 3 ++ small 200
    , "table " ++ Debug.toString (table 3 ++ table 200)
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
