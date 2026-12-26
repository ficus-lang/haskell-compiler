module Main exposing (main)

-- NUMLET with ERASE-1 (INTEG-12): the ten functions of firmiana-tests/numlet, then destructuring lets whose pattern holds an erased
-- one-constructor type (Id, Box, Outer/Inner) with a `number` variable inside: the value must come out as Elm's with erasing on and
-- off, --rc and --no-rc.
-- ERASED Id Box Outer Inner


type Id a
    = Id a


type Box
    = Box { p : Float, q : String }


type Inner a
    = Inner a


type Outer a
    = Outer (Inner a)


orig : Int -> ( Int, { p : Float, q : String } )
orig n =
    let
        ( r, _ ) =
            ( { p = 3, q = "x" }, n )
    in
    (\_ -> ( n, r )) ()


direct : Int -> ( ( Int, { p : Float, q : String } ), Float )
direct n =
    let
        ( r, _ ) =
            ( { p = 3, q = "x" }, n )
    in
    ( ( n, r ), r.p / 2 )


ctor : Int -> ( Int, { p : Float, q : String } )
ctor n =
    let
        (Id r) =
            Id { p = 3, q = "x" }
    in
    (\_ -> ( n, r )) ()


tuple : Int -> ( Int, ( Float, Float ) )
tuple n =
    let
        ( r, _ ) =
            ( ( 1, 2 ), n )
    in
    (\_ -> ( n, r )) ()


tupleMixed : Int -> ( Int, ( Int, Float ) )
tupleMixed n =
    let
        ( r, _ ) =
            ( ( 1, 2 ), n )
    in
    (\_ -> ( n, r )) ()


scalar : Int -> ( ( Int, Float ), ( Int, Int ) )
scalar n =
    let
        ( r, _ ) =
            ( 2 ^ 70, n )

        ( s, _ ) =
            ( 7 // 2, n )
    in
    ( (\_ -> ( n, r )) (), (\_ -> ( n, s * 2 )) () )


record : Int -> ( ( Int, Float ), ( Int, { p : Float, q : String } ) )
record n =
    let
        { w } =
            { w = 2 ^ 70, q = "x" }

        ( { p, q }, _ ) =
            ( { p = 3, q = "x" }, n )
    in
    ( (\_ -> ( n, w )) (), (\_ -> ( n, { p = p / 2, q = q } )) () )


nested : Int -> ( Int, { p : Float, q : String } )
nested n =
    let
        ( r, _ ) =
            ( { p = 3, q = "x" }, n )
    in
    (\_ -> (\_ -> (\k -> ( n + k, r )) 1) ()) ()


multi : Int -> ( Int, { p : Float, q : String }, { p : Float, q : String } )
multi n =
    let
        ( r, s, _ ) =
            ( { p = 3, q = "x" }, { p = 5, q = "y" }, n )
    in
    (\_ -> ( n, r, s )) ()


plain : Int -> ( Int, Int, Int )
plain n =
    let
        ( a, b ) =
            ( 10, 4 )

        ( r, _ ) =
            ( { p = 3, q = "x" }, n )
    in
    ( (\_ -> a // b + n) (), r.p + 1, n )


eraseTuple : Int -> ( Int, { p : Float, q : String } )
eraseTuple n =
    let
        ( Id r, _ ) =
            ( Id { p = 3, q = "x" }, n )
    in
    (\_ -> ( n, r )) ()


eraseScalar : Int -> ( Int, Float )
eraseScalar n =
    let
        ( Id x, _ ) =
            ( Id (2 ^ 70), n )
    in
    (\_ -> ( n, x )) ()


eraseAs : Int -> ( Int, { p : Float, q : String }, Id { p : Float, q : String } )
eraseAs n =
    let
        ( (Id r) as whole, _ ) =
            ( Id { p = 3, q = "x" }, n )
    in
    (\_ -> ( n, r, whole )) ()


eraseNested : Int -> ( Int, ( Float, Float ) )
eraseNested n =
    let
        ( Outer (Inner t), _ ) =
            ( Outer (Inner ( 1, 2 )), n )
    in
    (\_ -> ( n, t )) ()


unId : Id a -> a
unId (Id a) =
    a


eraseRecord : Int -> ( Int, Id Float, Float )
eraseRecord n =
    let
        { w, k } =
            { w = Id (2 ^ 70), k = 7 }
    in
    (\_ -> ( n + k, w, unId w )) ()


eraseBox : Int -> ( Int, Box )
eraseBox n =
    let
        ( Box b, _ ) =
            ( Box { p = 3, q = "x" }, n )
    in
    (\_ -> ( n, Box { b | p = b.p / 2 } )) ()


eraseWild : Int -> ( Int, Int )
eraseWild n =
    let
        (Id _) =
            Id (2 ^ 70)

        ( Id _, m ) =
            ( Id { p = 3, q = "x" }, n )
    in
    (\_ -> ( n, m + 1 )) ()


eraseTwo : Int -> ( Int, Id { p : Float, q : String }, Id Float )
eraseTwo n =
    let
        ( Id r, Id s, _ ) =
            ( Id { p = 3, q = "x" }, Id (2 ^ 70), n )
    in
    (\_ -> ( n, Id r, Id s )) ()


out : List String
out =
    [ "orig: " ++ Debug.toString (orig 2)
    , "direct: " ++ Debug.toString (direct 2)
    , "ctor: " ++ Debug.toString (ctor 2)
    , "tuple: " ++ Debug.toString (tuple 2)
    , "tupleMixed: " ++ Debug.toString (tupleMixed 2)
    , "scalar: " ++ Debug.toString (scalar 2)
    , "record: " ++ Debug.toString (record 2)
    , "nested: " ++ Debug.toString (nested 2)
    , "multi: " ++ Debug.toString (multi 2)
    , "plain: " ++ Debug.toString (plain 2)
    , "eraseTuple: " ++ Debug.toString (eraseTuple 2)
    , "eraseScalar: " ++ Debug.toString (eraseScalar 2)
    , "eraseAs: " ++ Debug.toString (eraseAs 2)
    , "eraseNested: " ++ Debug.toString (eraseNested 2)
    , "eraseRecord: " ++ Debug.toString (eraseRecord 2)
    , "eraseBox: " ++ Debug.toString (eraseBox 2)
    , "eraseWild: " ++ Debug.toString (eraseWild 2)
    , "eraseTwo: " ++ Debug.toString (eraseTwo 2)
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
