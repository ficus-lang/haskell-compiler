module Main exposing (main)

import Html exposing (text)


-- how often the right hand side runs: once when its names are used at one type, also beside names of one type and unused ones


beside : Int -> ( Float, Int )
beside n =
    let
        ( { p }, m, _ ) =
            Debug.log "beside" ( { p = 3 }, n + 1, "x" )
    in
    ( p / 2, m )


unused : Int -> Int
unused n =
    let
        ( _, k ) =
            Debug.log "unused" ( n, [ 1, 2 ] )
    in
    n


wild : Int -> Int
wild n =
    let
        _ =
            Debug.log "wild" ( [], 3 )
    in
    n


deadUse : Int -> Int
deadUse n =
    let
        ( k, m ) =
            Debug.log "deadUse" ( [ 1, 2 ], n )

        never x =
            x :: k
    in
    m + n


sameType : Int -> Float
sameType n =
    let
        ( a, b ) =
            Debug.log "sameType" ( \x -> x + 1, 2 )

        go i x =
            if i <= 0 then
                x

            else
                go (i - 1) (a x)
    in
    go n 0.5


main =
    let
        _ =
            Debug.log "1" ( beside 3, unused 3, wild 3 )

        _ =
            Debug.log "2" ( deadUse 3, sameType 3 )
    in
    text "done"
