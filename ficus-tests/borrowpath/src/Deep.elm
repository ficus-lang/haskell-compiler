module Deep exposing (main)

-- PERF-borrow, the stack: ten million steps of functions that call each other in tail position. Each looks at its chain on one path and
-- returns a part of it on another, so the path rule alone would let it borrow the chain; but the chain of every second step is made for
-- the call, and the caller would have to drop it afterwards: not a tail call any more.

import Platform


type Chain
    = End
    | Link (List Int) Chain


-- recursive, so that it is not inlined: a constructor in the call would be taken apart at compile time


chain : Int -> Int -> Chain
chain k n =
    if k <= 0 then
        End

    else
        Link [ n, k ] (chain (k - 1) n)


ping : Int -> Chain -> List Int
ping n c =
    case c of
        Link xs rest ->
            if n <= 0 then
                xs

            else
                pong (n - 1) rest

        End ->
            pong (n - 1) (chain 1 n)


pong : Int -> Chain -> List Int
pong n c =
    case c of
        Link xs rest ->
            if n <= 1 then
                n :: xs

            else
                ping (n - 1) rest

        End ->
            ping (n - 1) (chain 2 n)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "ping" (ping 10000000 End)

                    _ =
                        Debug.log "pong" (pong 10000001 (Link [ 1 ] End))
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
