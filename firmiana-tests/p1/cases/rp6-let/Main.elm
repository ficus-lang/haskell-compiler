module Main exposing (main)


unusedAccessor : Int -> Int
unusedAccessor n =
    let
        g =
            .width
    in
    n


unusedFunction : Int -> Int
unusedFunction n =
    let
        h r =
            { r | width = r.width + n }
    in
    n + 1


lines : List String
lines =
    [ String.fromInt (unusedAccessor 4 + unusedFunction 5) ]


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
