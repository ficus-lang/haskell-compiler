module FieldConst exposing (main)

-- FIX-FIELDS: top level constants of records with field names that are not ASCII (the compiler computes them: Firmiana.Mono.Cte), against the
-- same values made at run time.


type alias P =
    { é : Int, ab : Int }


type alias Q =
    { λ : String, ab : Int, a中 : List Int, abcd : P }


one : P
one =
    P 1 10


literal : P
literal =
    { ab = 10, é = 1 }


table : List P
table =
    List.map2 P (List.range 1 5) (List.map (\x -> x * 10) (List.range 1 5))


computed : P
computed =
    List.foldl (\p acc -> { acc | é = acc.é + p.é, ab = acc.ab + p.ab }) (P 0 0) table


deep : Q
deep =
    Q (String.repeat 3 "λ") 7 (List.range 1 4) computed


total : Int
total =
    deep.abcd.é * 1000 + deep.abcd.ab + List.length deep.a中


makeP : Int -> P
makeP n =
    P n (n * 10)


makeTable : Int -> List P
makeTable n =
    List.map makeP (List.range n 5)


makeDeep : Int -> Q
makeDeep n =
    Q (String.repeat (n + 2) "λ") (n + 6) (List.range n 4) (P (n * 15) (n * 150))


show : String -> a -> ()
show label x =
    let
        _ =
            Debug.log label x
    in
    ()


checks : Int -> List ()
checks n =
    [ show "one" ( one, makeP n )
    , show "one fields" ( one.é, one.ab )
    , show "one equal" ( one == makeP n, literal == makeP n, one == literal )
    , show "table" table
    , show "table equal" (table == makeTable n)
    , show "computed" computed
    , show "deep" deep
    , show "deep equal" ( deep == makeDeep n, makeDeep n )
    , show "total" total
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (checks (List.length [ () ])), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
