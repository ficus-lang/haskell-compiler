module QAlias exposing (main)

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

loudF : Char -> Char
loudF = loud

f : Int -> String -> Int
f n s =
    case ( pick n, loudF 'x' ) of
        ( A, c ) -> Char.toCode c
        _ -> 9
