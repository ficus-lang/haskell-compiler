module Main exposing (main)

-- Extensible records: a type whose field is one stays boxed (its layout is the row's), also at the end of a chain; a type that holds a
-- closed record does not.
-- ERASED Closed Fun
-- BOXED Ext Via


type Id a
    = Id a


type Ext r
    = Ext { r | x : Int }


type Via r
    = Via (Id { r | x : Int })


type Closed
    = Closed { x : Int, y : String }


type Fun r
    = Fun ({ r | x : Int } -> Int)


getX : Ext r -> Int
getX (Ext rec) =
    rec.x


bump : Ext r -> Ext r
bump (Ext rec) =
    Ext { rec | x = rec.x + 1 }


via : Via r -> Int
via (Via (Id rec)) =
    rec.x


whole : Ext r -> { r | x : Int }
whole (Ext rec) =
    rec


call : Fun r -> { r | x : Int } -> Int
call (Fun f) rec =
    f rec


out : List String
out =
    [ String.fromInt (getX (Ext { x = 1 }))
    , String.fromInt (getX (bump (Ext { x = 1, y = "why" })))
    , Debug.toString (whole (bump (Ext { a = 1.5, x = 1, z = [ 'c' ] })))
    , Debug.toString (Ext { x = 1, y = "why" })
    , String.fromInt (via (Via (Id { x = 3, w = () })))
    , Debug.toString (Via (Id { x = 3, w = () }))
    , Debug.toString (Closed { x = 1, y = "closed" })
    , (\(Closed { y }) -> y) (Closed { x = 1, y = "closed" })
    , String.fromInt (call (Fun .x) { x = 12, y = 2 })
    , String.fromInt (call (Fun (\r -> r.x * r.y)) { x = 12, y = 2 })
    , Debug.toString (Ext { x = 1, y = "a" } == Ext { x = 1, y = "a" })
    , Debug.toString (List.map getX [ Ext { x = 1, y = 'a' }, Ext { x = 2, y = 'b' } ])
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
