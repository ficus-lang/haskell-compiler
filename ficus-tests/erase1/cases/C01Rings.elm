module Main exposing (main)

-- Types that contain only themselves or each other keep their object; everything that leads into one or out through a type that has
-- an object of its own does not.
-- ERASED Open Leads Rose Fun Rec Twice Loop
-- BOXED Self A B Via C1 C2 C3 Grow


type Self
    = Self Self


type A
    = A B


type B
    = B A


type Id a
    = Id a


type Via
    = Via (Id Via)


type C1
    = C1 (Id (Id C2))


type C2
    = C2 C3


type C3
    = C3 (Id C1)


type Grow a
    = Grow (Grow (List a))


type Leads
    = Leads Self


type Open
    = Open (Maybe Open)


type Rose
    = Rose (List Rose)


type Fun
    = Fun (Fun -> Int)


type Rec
    = Rec { next : Maybe Rec, value : Int }


type Twice a
    = Twice (Id (Id a))


type Loop
    = Loop { self : () -> Loop, n : Int }


depth : Open -> Int
depth (Open inner) =
    case inner of
        Nothing ->
            0

        Just next ->
            1 + depth next


build : Int -> Open
build n =
    if n <= 0 then
        Open Nothing

    else
        Open (Just (build (n - 1)))


size : Rose -> Int
size (Rose kids) =
    1 + List.sum (List.map size kids)


rose : Int -> Rose
rose n =
    Rose (List.map rose (List.range 0 (n - 1)))


apply : Fun -> Int
apply ((Fun f) as whole) =
    f whole


sumRec : Rec -> Int
sumRec (Rec { next, value }) =
    value + Maybe.withDefault 0 (Maybe.map sumRec next)


count : Int -> Loop
count n =
    Loop { self = \_ -> count (n + 1), n = n }


steps : Int -> Loop -> Int
steps k (Loop l) =
    if k <= 0 then
        l.n

    else
        steps (k - 1) (l.self ())


absurd : Self -> Int
absurd (Self next) =
    absurd next


out : List String
out =
    [ Debug.toString (build 3)
    , String.fromInt (depth (build 200))
    , Debug.toString (rose 3)
    , String.fromInt (size (rose 6))
    , String.fromInt (apply (Fun (\_ -> 5)))
    , String.fromInt (apply (Fun (\(Fun _) -> 6)))
    , Debug.toString (Rec { next = Just (Rec { next = Nothing, value = 1 }), value = 2 })
    , String.fromInt (sumRec (Rec { next = Just (Rec { next = Nothing, value = 1 }), value = 2 }))
    , Debug.toString (Twice (Id (Id 'x')))
    , String.fromInt (steps 10 (count 5))
    , Debug.toString (List.map absurd [])
    , Debug.toString (build 2 == build 2)
    , Debug.toString (rose 2 /= rose 3)
    , Debug.toString (List.length (List.map (\(Leads s) -> absurd s) []))
    , Debug.toString (List.map (\(A (B a)) -> a) [])
    , Debug.toString (List.map (\(Via (Id v)) -> v) [])
    , Debug.toString (List.map (\(C1 (Id (Id (C2 (C3 x))))) -> x) [])
    , String.fromInt (List.length (List.map (\(Grow g) -> g) []))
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
