module Main exposing (main)

-- Debug.toString and Debug.log print the constructor, with Elm's parentheses, at every depth.
-- ERASED Id Neg Txt Fn Rec Un Bag


import Array
import Dict
import Set


type Id a
    = Id a


type Neg
    = Neg Int


type Txt
    = Txt String


type Fn
    = Fn (Int -> Int)


type Rec
    = Rec { a : Neg, b : Txt }


type Un
    = Un ()


type Bag
    = Bag (Dict.Dict Int Neg)


type Two
    = Two Neg Txt
    | None


logged : Neg
logged =
    Debug.log "neg" (Neg -4)


chain : Id (Id Neg)
chain =
    Debug.log "chain" (Id (Id logged))


out : List String
out =
    [ Debug.toString (Neg 3)
    , Debug.toString (Neg -3)
    , Debug.toString (Id -1.5)
    , Debug.toString (Id (Neg -3))
    , Debug.toString (Id (Id (Id 1)))
    , Debug.toString (Txt "quote \" and \\ and\n")
    , Debug.toString (Id 'c')
    , Debug.toString (Id [ 1, 2 ])
    , Debug.toString (Id [])
    , Debug.toString (Id ( 1, Neg 2 ))
    , Debug.toString (Id Nothing)
    , Debug.toString (Id (Just 1))
    , Debug.toString (Id (Just (Neg 1)))
    , Debug.toString (Fn (\x -> x))
    , Debug.toString Id
    , Debug.toString (Rec { a = Neg 1, b = Txt "b" })
    , Debug.toString (Id {})
    , Debug.toString (Un ())
    , Debug.toString (Bag (Dict.fromList [ ( 1, Neg 1 ), ( 2, Neg -2 ) ]))
    , Debug.toString (Id (Set.fromList [ 3, 1, 2 ]))
    , Debug.toString (Id Set.empty)
    , Debug.toString (Id (Array.fromList [ Neg 1, Neg 2 ]))
    , Debug.toString [ Two (Neg 1) (Txt "x"), Two (Neg -1) (Txt ""), None ]
    , Debug.toString { f = Id True, g = Neg 0 }
    , Debug.toString chain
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
