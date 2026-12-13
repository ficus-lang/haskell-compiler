module Main exposing (main)

-- `==` compares the fields: wrappers of scalars, strings, structs, functions behind the identity test, containers of wrappers, and
-- wrappers as parts of keys. (`x == x` on a NaN inside a wrapper is left out: Elm's answer depends on --optimize.)
-- ERASED Meters Name Deep Many Op Pt Wrapped


type Meters
    = Meters Float


type Name
    = Name String


type Deep
    = Deep Name


type Many
    = Many (List Meters)


type Op
    = Op (Int -> Int)


type Pt
    = Pt { x : Meters, y : Name }


type Wrapped a
    = Wrapped a


type Shape
    = Dot Pt
    | Line Pt Pt


same : Wrapped a -> Wrapped a -> Bool
same a b =
    a == b


inc : Int -> Int
inc n =
    n + 1


op : Op
op =
    Op inc


out : List String
out =
    List.map Debug.toString
        [ Meters 1.5 == Meters 1.5
        , Meters 1.5 == Meters 2.5
        , Meters 0 == Meters -0.0
        , Name ("a" ++ "b") == Name "ab"
        , Name "a" /= Name "b"
        , Deep (Name "x") == Deep (Name (String.fromChar 'x'))
        , Many [ Meters 1, Meters 2 ] == Many [ Meters 1, Meters 2 ]
        , Many [ Meters 1 ] == Many [ Meters 1, Meters 2 ]
        , op == op
        , Pt { x = Meters 1, y = Name "p" } == Pt { x = Meters 1, y = Name "p" }
        , Pt { x = Meters 1, y = Name "p" } == Pt { x = Meters 1, y = Name "q" }
        , same (Wrapped 1) (Wrapped 1)
        , same (Wrapped "1") (Wrapped "2")
        , same (Wrapped ( 1, "a" )) (Wrapped ( 1, "a" ))
        , same (Wrapped (Wrapped 'c')) (Wrapped (Wrapped 'c'))
        , same (Wrapped ()) (Wrapped ())
        , same (Wrapped True) (Wrapped False)
        , [ Just (Name "a"), Nothing ] == [ Just (Name "a"), Nothing ]
        , Dot (Pt { x = Meters 1, y = Name "p" }) == Dot (Pt { x = Meters 1, y = Name "p" })
        , Line (Pt { x = Meters 1, y = Name "p" }) (Pt { x = Meters 1, y = Name "p" }) == Dot (Pt { x = Meters 1, y = Name "p" })
        , ( Name "t", Meters 3 ) == ( Name "t", Meters 3 )
        , { a = Name "t" } /= { a = Name "t" }
        , List.member (Name "z") [ Name "y", Name "z" ]
        , List.member (Pt { x = Meters 4, y = Name "p" }) []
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
