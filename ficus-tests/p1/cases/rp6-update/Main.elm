module Main exposing (main)


setW : Int -> { r | width : Int } -> { r | width : Int }
setW n r =
    { r | width = n }


use : a -> Int
use _ =
    1


lines : List String
lines =
    [ String.fromInt (use setW + use (setW 3))
    , Debug.toString (setW 5 { width = 1, height = "x", b = [ 2 ] })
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
