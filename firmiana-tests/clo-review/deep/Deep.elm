module Deep exposing (main)


-- REV-1, finding 2 (repaired in CLO-FIX1): continuation passing with a result of 24 bytes needed 64 bytes of C stack a step and
-- more, so the 1 GB stack was full before 16 M steps. run.py changes the number of steps for WebAssembly


type Step
    = Done Int Int String
    | Fail Int
    | Stop


build : Int -> (Int -> Step) -> Step
build n k =
    if n <= 0 then k 0
    else build (n - 1) (if modBy 2 n == 0 then (\x -> if x < 0 then Stop else k (x + 1)) else (\x -> k (x + 2)))


use : (Int -> Step) -> Int -> Int
use f x =
    case f x of
        Done y z s -> y + z + String.length s
        Fail y -> -y
        Stop -> -1


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = Debug.log "r" (List.map (\g -> use g 16000000) [ \n -> build n (\x -> Done x 1 "s"), \n -> build n (\x -> if x > 5 then Fail x else Stop) ]) in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
