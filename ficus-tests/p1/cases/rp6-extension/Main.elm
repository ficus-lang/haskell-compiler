module Main exposing (main)


area : { r | width : Int, height : Int } -> Int
area r =
    r.width * r.height


lines : List String
lines =
    [ String.fromInt (List.length [ area, area ])
    , String.fromInt (area { width = 3, height = 4, depth = "d" })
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
