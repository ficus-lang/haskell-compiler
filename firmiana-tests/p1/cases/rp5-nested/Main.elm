module Main exposing (main)

type alias Named r =
    { r | name : String }


type T r s
    = T { r | inner : { s | y : Int } }


innerY : { r | inner : { s | y : Int } } -> Int
innerY r =
    r.inner.y


bumpY : { s | y : Int } -> { s | y : Int }
bumpY s =
    { s | y = s.y + 1 }


bumpInner : { r | inner : { s | y : Int } } -> { r | inner : { s | y : Int } }
bumpInner r =
    { r | inner = bumpY r.inner }


patInner : { r | inner : { s | y : Int, label : String } } -> String
patInner { inner } =
    inner.label ++ String.fromInt inner.y


greet : Named r -> String
greet n =
    "hi " ++ n.name


rename : Named r -> Named r
rename n =
    { n | name = String.toUpper n.name }


fromT : T r s -> Int
fromT (T r) =
    r.inner.y + innerY r


lines : List String
lines =
    [ String.fromInt (innerY { inner = { y = 1 } } + innerY { a = "a", inner = { y = 2, z = 0.5 } })
    , Debug.toString (bumpInner { inner = { y = 1, q = "q" }, other = [ 1 ] })
    , patInner { inner = { y = 3, label = "L", more = True }, n = 1 }
    , greet { name = "x", age = 3 } ++ greet { name = "y" }
    , Debug.toString (rename { name = "abc", id = 7 })
    , String.fromInt (fromT (T { inner = { y = 4, w = "w" }, k = 1 }))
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
