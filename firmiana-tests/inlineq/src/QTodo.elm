module QTodo exposing (main)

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

f : Int -> String -> Int
f n s =
    case ( pick n, String.map boom s ) of
        ( A, t ) -> String.length t
        _ -> 9

boom : Char -> Char
boom c = Debug.todo "boom"
