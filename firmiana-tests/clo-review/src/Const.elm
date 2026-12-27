module Const exposing (main)


-- REV-1, finding 1: a constant of the type, given back by a function that returns slots, is not compiled ("it returns slots of another type")


type Step
    = Done Int String
    | Loop Int
    | Stop


start : Step
start =
    Done 1 "x"


next : Int -> Step
next n =
    if n > 5 then start
    else if n > 3 then Loop (n + 1)
    else if n > 1 then Done n "y"
    else Stop


run : (Int -> Step) -> Int -> Int
run f n =
    case f n of
        Done a s -> a + String.length s
        Loop k -> run f (k - 4)
        Stop -> 0


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = Debug.log "r" ( List.map (run next) [ 0, 2, 4, 6 ], run next 9, case next 4 of
                                                                                                                  Loop k -> k
                                                                                                                  _ -> 0 ) in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
