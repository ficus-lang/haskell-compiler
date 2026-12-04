module Main exposing (main)

type Meaning
    = Open
    | Close


type T r
    = T { r | x : Int, label : String }


renderBox { top, right, bottom, left } =
    String.fromInt top ++ "px " ++ String.fromInt right ++ "px " ++ String.fromInt bottom ++ "px " ++ String.fromInt left ++ "px"


countOpen : List { b | meaning : Meaning, name : String } -> Int
countOpen items =
    let
        isOpen : { a | meaning : Meaning } -> Bool
        isOpen { meaning } =
            case meaning of
                Open ->
                    True

                Close ->
                    False
    in
    List.length (List.filter isOpen items)


zetaFirst : { r | zeta : String, a : List Int } -> String
zetaFirst { zeta, a } =
    zeta ++ Debug.toString a


viaCase : { r | x : Int, y : Int } -> Int
viaCase r =
    case r of
        { x, y } ->
            x * y


inTuple : ( { r | x : Int }, Int ) -> Int
inTuple ( { x }, n ) =
    x + n


fromT : T r -> String
fromT (T { x, label }) =
    label ++ String.fromInt x


element { x, label } k =
    \m -> label ++ String.fromInt (x + k + m)


lines : List String
lines =
    [ renderBox { top = 1, right = 2, bottom = 3, left = 4 }
    , renderBox { top = 5, right = 6, bottom = 7, left = 8, extra = "e" }
    , String.fromInt (countOpen [ { meaning = Open, name = "a" }, { meaning = Close, name = "b" }, { meaning = Open, name = "c" } ])
    , zetaFirst { zeta = "z", a = [ 1, 2 ], mid = 0.5 }
    , String.fromInt (viaCase { x = 6, y = 7, s = "s" } + viaCase { x = 1, y = 1 })
    , String.fromInt (inTuple ( { x = 1, w = [ "w" ] }, 2 ))
    , fromT (T { x = 3, label = "t", more = 1.5 }) ++ fromT (T { x = 4, label = "u" })
    , String.join "," (List.map (\{ x } -> String.fromInt x) [ { x = 1, q = "a" }, { x = 2, q = "b" } ])
    , (element { x = 1, label = "e", y = 9 } 10) 100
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
