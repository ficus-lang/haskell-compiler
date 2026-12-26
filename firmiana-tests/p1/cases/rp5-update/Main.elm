module Main exposing (main)

type T r
    = T { r | x : Int }


bump : { r | x : Int } -> { r | x : Int }
bump r =
    { r | x = r.x + 1 }


move : { r | x : Int, y : Int, tag : String } -> { r | x : Int, y : Int, tag : String }
move r =
    { r | y = r.y * 2, tag = r.tag ++ "!", x = r.x - 1 }


bumpT : T r -> T r
bumpT (T r) =
    T { r | x = r.x + 100 }


bumpN : Int -> { r | x : Int } -> { r | x : Int }
bumpN n r =
    List.foldl (\_ acc -> bump acc) r (List.range 1 n)


lines : List String
lines =
    [ Debug.toString (bump { x = 1, name = "a" })
    , Debug.toString (bump (bump { x = 1, list = [ 1, 2 ], f = 2.5 }))
    , Debug.toString (move { x = 1, y = 2, tag = "t", other = Just "o" })
    , Debug.toString (bumpT (T { x = 0, w = "w" }))
    , Debug.toString (bumpN 5 { x = 0, z = { inner = "i" } })
    , Debug.toString (bumpN 3 { x = 0 })
    ]


logAll : List String -> ()
logAll items =
    List.foldl (\s acc -> let _ = Debug.log "r" s in acc) () items


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = logAll lines in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
