module QLocal exposing (main)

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

g : (Char -> Char) -> Int -> String -> Int
g h n s =
    case ( pick n, String.map h s ) of
        ( A, t ) -> String.length t
        _ -> 9

f : Int -> String -> Int
f n s = g loud n s + g Char.toUpper n s
