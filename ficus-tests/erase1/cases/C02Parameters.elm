module Main exposing (main)

-- The choice is the same at every use: `Id a` at each class of `a`, through polymorphic functions, containers, tuples, records,
-- closures and partial applications; a struct goes in and out of its box at the same places as without the type.
-- ERASED Id Const Pair Wrap Phantom Nest


type Id a
    = Id a


type Const a b
    = Const a


type Pair a b
    = Pair ( a, b )


type Wrap a
    = Wrap { value : a, label : String }


type Phantom a
    = Phantom Int


type Nest a
    = Nest (Id (Const a Int))


type Color
    = Red
    | Green


type alias Point =
    { x : Int, y : Float }


map : (a -> b) -> Id a -> Id b
map f (Id a) =
    Id (f a)


get : Id a -> a
get (Id a) =
    a


andThen : (a -> Id b) -> Id a -> Id b
andThen f (Id a) =
    f a


swap : Pair a b -> Pair b a
swap (Pair ( a, b )) =
    Pair ( b, a )


relabel : String -> Wrap a -> Wrap a
relabel label (Wrap w) =
    Wrap { w | label = label ++ w.label }


keep : Const a b -> Const a c
keep (Const a) =
    Const a


un : Nest a -> a
un (Nest (Id (Const a))) =
    a


twice : (a -> a) -> a -> a
twice f =
    f >> f


all : (a -> String) -> a -> List String
all show a =
    [ show (get (Id a))
    , Debug.toString (map (\x -> ( x, 1 )) (Id 2))
    , show (get (map identity (Id a)))
    , show (get (andThen Id (Id a)))
    , show (get (get (Id (Id a))))
    , show (un (Nest (Id (Const a))))
    , String.concat (List.map (get >> show) [ Id a, Id a ])
    , String.concat (List.map (\(Id x) -> show x) (List.repeat 2 (Id a)))
    , Maybe.withDefault "none" (Maybe.map (\(Id x) -> show x) (Just (Id a)))
    , (\( Id x, Id y ) -> show x ++ show y) ( Id a, Id a )
    , (\{ p, q } -> show (get p) ++ show (get q)) { p = Id a, q = Id a }
    , show (Tuple.first ((\(Pair ab) -> ab) (swap (Pair ( "other", a )))))
    , (\(Wrap w) -> w.label ++ show w.value) (relabel "new " (Wrap { value = a, label = "old " }))
    , (\(Const x) -> show x) (keep (Const a))
    , show (get (twice (map identity) (Id a)))
    ]


out : List String
out =
    List.concat
        [ all String.fromInt 7
        , all String.fromFloat 2.5
        , all String.fromChar 'q'
        , all identity "text"
        , all Debug.toString Green
        , all Debug.toString True
        , all Debug.toString ()
        , all Debug.toString [ 1, 2 ]
        , all Debug.toString (Just 'c')
        , all (\p -> Debug.toString (p.x + round p.y)) (Point 3 4.5)
        , all Debug.toString ( 1, "two" )
        , all Debug.toString ( 1, Point 1 2, "three" )
        , all (\f -> String.fromInt (f 4)) (\x -> x * 2)
        , all (\(Id { x }) -> String.fromInt x) (Id (Point 8 9))
        , [ Debug.toString (Phantom 3), Debug.toString ((\(Phantom n) -> n) (Phantom 4)) ]
        , [ Debug.toString [ Id Red, Id Green ], Debug.toString (Pair ( 'a', Id "b" )) ]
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
