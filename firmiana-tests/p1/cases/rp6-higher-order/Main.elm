module Main exposing (main)


w : { r | width : Int } -> Int
w r =
    r.width


use : a -> Int
use _ =
    1


apply : (a -> b) -> a -> b
apply f x =
    f x


lines : List String
lines =
    [ String.fromInt (apply w { width = 3, name = "x" })
    , Debug.toString (List.map (\_ -> 0) [ w ])
    , String.fromInt (use .depth + use (Maybe.map w Nothing))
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
