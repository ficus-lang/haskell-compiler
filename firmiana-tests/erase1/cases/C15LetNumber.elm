module Main exposing (main)

-- DESTRUCT-poly: the literal `3` at Float in a let pattern. gen.py had to leave it out ("a `number` captured from a let pattern"): a
-- local function that uses the name was an XFAIL before Firmiana.Mono.Spec.DestructPoly, the name was bound as an Int and read as a Float
-- (docs/DESTRUCT-POLY-NOTE.md, a name of a let pattern used in a local function).
-- ERASED Id Meters


type Id a
    = Id a


type Meters
    = Meters Float


scale : Float -> ( Float, Meters )
scale x =
    let
        ( k, Id start ) =
            ( 3, Id 4 )

        g z =
            z * k + start
    in
    ( g x, Meters (g 0.5) )


boxes : Float -> Int -> List String
boxes x n =
    let
        ( Id small, ( big, _ ) ) =
            ( Id [ Id 1, Id 2 ], ( Id 7, n ) )

        add (Id v) =
            Id v :: big :: small
    in
    [ Debug.toString (List.map (\(Id v) -> v / 2) (add (Id x))), Debug.toString (add (Id n)), Debug.toString (Meters (List.sum (List.map (\(Id v) -> v) (add (Id x))))) ]


out : List String
out =
    Debug.toString (scale 1.5) :: boxes 0.25 5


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
