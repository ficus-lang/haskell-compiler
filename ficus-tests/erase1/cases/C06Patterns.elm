module Main exposing (main)

-- Constructors of erased types in every place a pattern or a function can stand.
-- ERASED Age Name Outer Inner Pick Cell Flag Spot


type Age
    = Age Int


type Name
    = Name String


type Inner
    = Inner Age


type Outer
    = Outer Inner


type Cell a
    = Cell (Maybe a)


type Flag
    = Flag Bool


type Pick
    = Pick Choice


type Choice
    = One Age
    | Two Name Age
    | Neither


f1 : Age -> String
f1 age =
    case age of
        Age 0 ->
            "zero"

        Age 1 ->
            "one"

        Age n ->
            "n" ++ String.fromInt n


f2 : Name -> Int
f2 name =
    case name of
        Name "ann" ->
            1

        Name "bob" ->
            2

        Name _ ->
            3


f3 : Outer -> Int
f3 (Outer (Inner (Age n))) =
    n


f4 : Outer -> Int
f4 outer =
    case outer of
        Outer (Inner (Age 5)) ->
            500

        Outer ((Inner (Age n)) as inner) ->
            n + f3 (Outer inner)


f5 : Cell (Cell Int) -> Int
f5 cell =
    case cell of
        Cell Nothing ->
            0

        Cell (Just (Cell Nothing)) ->
            1

        Cell (Just (Cell (Just n))) ->
            n


f6 : Flag -> Flag -> String
f6 a b =
    case ( a, b ) of
        ( Flag True, Flag True ) ->
            "both"

        ( Flag False, _ ) ->
            "not a"

        ( _, Flag False ) ->
            "not b"


f7 : Pick -> Int
f7 (Pick choice) =
    case choice of
        One (Age n) ->
            n

        Two (Name s) (Age n) ->
            String.length s + n

        Neither ->
            -1


f8 : List Age -> Int
f8 ages =
    case ages of
        [] ->
            0

        [ Age only ] ->
            only

        (Age a) :: (Age b) :: rest ->
            a * b + f8 rest


f9 : { who : Name, age : Age } -> String
f9 { who, age } =
    let
        (Name n) =
            who

        ((Age a) as whole) =
            age

        (Age _) =
            whole
    in
    n ++ String.fromInt a ++ f1 whole


f10 : Age -> Int
f10 _ =
    10


type Spot
    = Spot { x : Int, y : String }


f11 : ( Spot, ( Int, { x : Int, y : String } ) ) -> ( Spot, { x : Int, y : String }, String )
f11 p =
    let
        ( (Spot at) as spot, ( n, { x } as rec ) ) =
            p
    in
    if n + x > 0 then
        ( spot, rec, at.y )

    else
        ( Spot rec, at, "" )


f12 : List ( Spot, Int ) -> List Spot
f12 spots =
    case spots of
        ( (Spot { x }) as spot, n ) :: rest ->
            if x == n then
                spot :: f12 rest

            else
                f12 rest

        [] ->
            []


local : Int -> Int
local n =
    let
        add (Age a) (Age b) =
            Age (a + b + n)

        go k (Age acc) =
            if k <= 0 then
                acc

            else
                go (k - 1) (Age (acc + k))

        (Age total) =
            add (Age 1) (Age 2)
    in
    total + go 10 (Age 0)


over : (Int -> Age) -> Int -> String
over make n =
    f1 (make n)


out : List String
out =
    [ String.join "," (List.map f1 [ Age 0, Age 1, Age 2 ])
    , String.join "," (List.map (f2 >> String.fromInt) [ Name "ann", Name "bob", Name "cy" ])
    , String.fromInt (f3 (Outer (Inner (Age 4))))
    , Debug.toString (List.map (Age >> Inner >> Outer >> f4) [ 5, 6 ])
    , Debug.toString (List.map f5 [ Cell Nothing, Cell (Just (Cell Nothing)), Cell (Just (Cell (Just 7))) ])
    , String.join "," [ f6 (Flag True) (Flag True), f6 (Flag False) (Flag True), f6 (Flag True) (Flag False) ]
    , Debug.toString (List.map (Pick >> f7) [ One (Age 3), Two (Name "four") (Age 4), Neither ])
    , Debug.toString (List.map f8 [ [], [ Age 2 ], [ Age 2, Age 3, Age 4 ], List.map Age [ 1, 2, 3, 4 ] ])
    , f9 { who = Name "dee", age = Age 1 }
    , String.fromInt (f10 (Age 1))
    , Debug.toString (f11 ( Spot { x = 1, y = "s" }, ( 2, { x = 3, y = "r" } ) ))
    , Debug.toString (f11 ( Spot { x = 1, y = "s" }, ( -9, { x = 3, y = "r" } ) ))
    , Debug.toString (f12 [ ( Spot { x = 1, y = "s" }, 1 ), ( Spot { x = 1, y = "t" }, 2 ), ( Spot { x = 3, y = "u" }, 3 ) ])
    , String.fromInt (local 100)
    , over Age 1
    , over (\n -> Age (n - 1)) 1
    , over (always (Age 9)) 1
    , Debug.toString (List.map2 (\(Age a) (Name n) -> ( n, a )) [ Age 1, Age 2 ] [ Name "a", Name "b" ])
    , Debug.toString (Maybe.map Name (Just "m"))
    , Debug.toString ([ 1, 2 ] |> List.map Age |> List.map (\(Age a) -> a + 1))
    , Debug.toString (Age <| 3)
    , Debug.toString (Just <| Cell <| Just <| Name "deep")
    , Debug.toString (List.foldl (\x (Age acc) -> Age (acc + x)) (Age 0) [ 1, 2, 3 ])
    , Debug.toString (if f3 (Outer (Inner (Age 1))) == 1 then Age 1 else Age 2)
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
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
