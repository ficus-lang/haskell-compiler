module QEq exposing (main)

type T = A | B

pick : Int -> T
pick n = if n > 0 then A else B

show : String -> () -> ()
show s m =
    let _ = Debug.log "r" s in m

loud : Char -> Char
loud c = Debug.log "c" c

main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\n m -> show (String.fromInt (f n "ab")) m) () [ 0, 1 ], Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }

same : (Int -> Int) -> (Int -> Int) -> Bool
same p q = p == q

f : Int -> String -> Int
f n s =
    case ( pick n, same negate abs ) of
        ( A, b ) -> if b then 1 else 2
        _ -> 9
