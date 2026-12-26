module Main exposing (main)

-- Rev 775: a constant whose type holds a Float at any depth is neither lifted nor shared, so `==` (which takes the identity shortcut, as
-- Elm's `===`) on two literals with a NaN is False, as in Elm, and on one list twice is True.
-- REFUSE author/project:Main.eqLists holds a Float
-- REFUSE author/project:Main.eqCalls holds a Float
-- REFUSE author/project:Main.eqSame holds a Float
-- NOLIFT author/project:Main.eqLists
-- NOLIFT author/project:Main.eqCalls
-- NOLIFT author/project:Main.eqSame
-- NOLIFT author/project:Main.eqDeep
-- LIFT author/project:Main.ints


type W
    = W Float Int


nan : Float
nan =
    0 / 0


zero : Float
zero =
    0


one : Float
one =
    1


fresh : () -> List Float
fresh () =
    [ 0 / 0 ]


eqLists : () -> Bool
eqLists () =
    [ nan ] == [ nan ]


eqCalls : () -> Bool
eqCalls () =
    fresh () == fresh ()


eqSame : () -> Bool
eqSame () =
    let
        xs =
            [ nan ]
    in
    xs == xs


eqDeep : () -> List Bool
eqDeep () =
    [ [ Just nan ] == [ Just nan ]
    , [ W nan 1 ] == [ W nan 1 ]
    , ( [ nan ], "a" ) == ( [ nan ], "a" )
    , { p = [ nan ] } == { p = [ nan ] }
    , [ [ zero ] ] == [ [ zero ] ]
    , [ Just one ] == [ Just one ]
    , [ [ nan ], [ nan ] ] == [ [ nan ], [ nan ] ]
    ]


ints : () -> List Bool
ints () =
    [ [ 1, 2, 3 ] == [ 1, 2, 3 ], [ Just 4 ] == [ Just 4 ], [ "a", "b" ] == [ "a", "b" ] ]


out : List String
out =
    [ "eqLists " ++ Debug.toString (eqLists ())
    , "eqCalls " ++ Debug.toString (eqCalls ())
    , "eqSame " ++ Debug.toString (eqSame ())
    , "eqDeep " ++ Debug.toString (eqDeep ())
    , "ints " ++ Debug.toString (ints ())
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
