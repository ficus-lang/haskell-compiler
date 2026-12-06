module Main exposing (main)


w : { r | width : Int } -> Int
w r =
    r.width


use : a -> Int
use _ =
    1


lines : List String
lines =
    [ String.fromInt (use w) ]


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
