module QFold exposing (main)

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
        { init = \_ -> ( List.foldl (\n m -> show (String.fromInt (f n "ab")) m) () [ 1, 0 ], Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }

count : Char -> Int -> Int
count c k = Debug.log "k" (k + Char.toCode c)

f : Int -> String -> Int
f n s =
    case ( pick n, String.foldl count 0 s ) of
        ( A, k ) -> k
        _ -> 9
