module Main exposing (main)

type T r
    = T { r | x : Int }


getX : { r | x : Int } -> Int
getX r =
    r.x


nameOf : { r | name : String, x : Int } -> String
nameOf r =
    r.name ++ ":" ++ String.fromInt (getX r)


fromT : T r -> Int
fromT (T r) =
    getX r * 10


sumX : List { r | x : Int } -> Int
sumX rs =
    case rs of
        [] ->
            0

        r :: rest ->
            r.x + sumX rest


twoLayouts : Int -> String
twoLayouts n =
    let
        pick rec =
            rec.x + n
    in
    String.fromInt (pick { x = 1, aa = "a" } + pick { x = 2, zzzzzz = 2.5, b = [ 1 ] })


lines : List String
lines =
    [ String.fromInt (getX { x = 3 } + getX { x = 4, a = "a" } + getX { longname = 1.5, x = 5, b = True })
    , nameOf { name = "n", x = 6, extra = [ "e" ] }
    , nameOf { x = 7, name = "m", zz = { q = 1 } }
    , String.fromInt (fromT (T { x = 8, s = "s" }) + fromT (T { x = 9 }))
    , String.fromInt (sumX [ { x = 1, f = 0.5 }, { x = 2, f = 1.5 } ] + sumX [ { x = 10 } ])
    , Debug.toString (List.map .x [ { x = 1, label = "a" }, { x = 2, label = "bb" } ])
    , twoLayouts 100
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
