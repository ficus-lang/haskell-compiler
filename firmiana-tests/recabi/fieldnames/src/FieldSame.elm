module FieldSame exposing (main)

-- FIX-FIELDS: field names that are not ASCII, all fields of one class: a field at the wrong place is a wrong value, not a crash. A record's
-- fields are in the order of Elm's `Name`: the length in bytes, then the bytes. By characters é, ö, λ and 𝑥 come before ab, abc and abcd; by
-- bytes ab comes before é, ö and λ, abc before a中, and abcd before a中 and 𝑥.

import Dict


type alias Two =
    { é : Int, ab : Int }


type alias Many =
    { ö : Int, abc : Int, a中 : Int, λ : Int, 𝑥 : Int, ab : Int, z : Int, abcd : Int, é : Int, añb : Int }


type alias Outer =
    { été : Two, abcd : Two, λ : Int }


type Shape
    = Shape Two Int
    | Named { ñ : Int, no : Int }


show : String -> a -> ()
show label x =
    let
        _ =
            Debug.log label x
    in
    ()


many : Int -> Many
many n =
    Many n (n + 1) (n + 2) (n + 3) (n + 4) (n + 5) (n + 6) (n + 7) (n + 8) (n + 9)


fields : Many -> List ( String, Int )
fields r =
    [ ( "ö", r.ö ), ( "abc", r.abc ), ( "a中", r.a中 ), ( "λ", r.λ ), ( "𝑥", r.𝑥 ), ( "ab", r.ab ), ( "z", r.z ), ( "abcd", r.abcd ), ( "é", r.é ), ( "añb", r.añb ) ]


ofPattern : Two -> Int
ofPattern { é, ab } =
    é * 100 + ab


ofMany : Many -> List Int
ofMany { 𝑥, abcd, a中, é, z } =
    [ 𝑥, abcd, a中, é, z ]


key : Two -> ( Int, Int )
key r =
    ( r.é, r.ab )


apply : (a -> b) -> a -> b
apply f x =
    f x


shapeText : Shape -> List Int
shapeText s =
    case s of
        Shape { é, ab } n ->
            [ é, ab, n ]

        Named { no, ñ } ->
            [ no, ñ ]


checks : Int -> List ()
checks n =
    let
        full =
            Two n (n * 10)

        partial =
            Two (n + 1)

        literal =
            { é = n, ab = n * 10 }

        outer =
            Outer (Two n 2) (Two 3 (n + 3)) (n + 4)
    in
    [ show "full" full
    , show "full fields" ( full.é, full.ab )
    , show "partial" (partial 20)
    , show "partial map" (List.map partial [ n, 2, 3 ])
    , show "value" (List.map2 Two [ n, 2, 3 ] [ 10, 20, 30 ])
    , show "value fields" (List.map key (List.map2 Two [ n, 2, 3 ] [ 10, 20, 30 ]))
    , show "apply" (apply (apply Two n) 7)
    , show "pipe" (n |> Two 5)
    , show "literal" literal
    , show "literal order" { ab = n, é = 2, a中 = 3, abc = 4, 𝑥 = 5, abcd = 6 }
    , show "update" { full | é = 77 }
    , show "update both" { full | ab = 78, é = n }
    , show "accessor" (List.map .é [ full, literal, partial 3 ])
    , show "accessor ab" (List.map .ab [ full, literal, partial 3 ])
    , show "pattern" (ofPattern full)
    , show "lambda pattern" (List.map (\{ ab, é } -> ab - é) [ full, literal ])
    , show "let pattern"
        (let
            { ab, é } =
                partial n
         in
         [ ab, é ]
        )
    , show "many" (many n)
    , show "many fields" (fields (many n))
    , show "many partial" (List.map fields (List.map (Many n 2 3 4 5 6 7 8 9) [ n, 11 ]))
    , show "many pattern" (ofMany (many n))
    , show "many update" (let m = many n in fields { m | 𝑥 = 0, ab = -1, a中 = -2, é = -3 })
    , show "nested" outer
    , show "nested fields" [ outer.été.é, outer.été.ab, outer.abcd.é, outer.abcd.ab, outer.λ ]
    , show "nested update" (let t = outer.été in { outer | été = { t | ab = 99 } })
    , show "custom" [ Shape full n, Named { ñ = n, no = 2 } ]
    , show "custom fields" (List.map shapeText [ Shape full n, Named { ñ = n, no = 2 }, Shape (partial 4) 5 ])
    , show "tuple" ( full, partial 2 )
    , show "maybe" (Maybe.map2 Two (Just n) (List.head [ 9 ]))
    , show "equal" ( full == literal, full == { ab = n * 10, é = n }, full == Two (n * 10) n )
    , show "equal many" ( many n == many 1, many n == many 2, [ partial 1 ] == [ Two 2 1 ] )
    , show "dict" (Dict.toList (Dict.fromList (List.map (\r -> ( key r, r )) [ Two 2 n, Two n 2, full ])))
    , show "toString" (Debug.toString full ++ Debug.toString (Just (partial 3)))
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (checks (List.length [ () ])), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
