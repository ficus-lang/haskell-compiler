module Main exposing (main)

import Html exposing (text)


-- destructuring lets in a top level value, a lambda, the arms of a case, a loop and a recursive local function


ops =
    let
        ( inc, zero ) =
            ( \x -> x + 1, 0 )

        up x =
            inc (inc x)
    in
    { i = up zero + 1, f = up 0.5, g = inc zero / 4 }


lam : List Int -> List ( Float, String )
lam ns =
    List.map
        (\n ->
            let
                ( half, pair ) =
                    ( \x -> x / 2, \x y -> ( y, x ) )

                flip x =
                    pair (half x) "v"
            in
            ( Tuple.second (flip (toFloat n)), Tuple.first (pair n "w") )
        )
        ns


arms : Maybe Int -> ( Float, List Float )
arms m =
    case m of
        Just n ->
            let
                ( xs, k ) =
                    ( [ 1, 2 ], toFloat n )

                g x =
                    x :: xs
            in
            ( k, g k )

        Nothing ->
            let
                { v } =
                    { v = 2 ^ 70 }
            in
            ( v, [ v ] )


loop : Int -> Float -> Float
loop n acc =
    let
        ( step, start ) =
            ( \x -> x + 1.5, 0 )

        ( k, _ ) =
            ( 1, start )
    in
    if n <= start then
        acc

    else
        loop (n - k) (step acc + k)


rec : Int -> ( List Int, List String, List String )
rec n =
    let
        ( end, put ) =
            ( [], \x xs -> x :: xs )

        down i x =
            if i <= 0 then
                end

            else
                put x (up (i - 1) x)

        up i x =
            if i <= 0 then
                put x end

            else
                put x (down (i - 1) x)
    in
    ( n :: down n 1, List.map String.fromInt (up n 2), put "a" end )


main =
    let
        _ =
            Debug.log "ops" ops

        _ =
            Debug.log "lam" (lam [ 1, 2 ])

        _ =
            Debug.log "arms" ( arms (Just 3), arms Nothing )

        _ =
            Debug.log "loop" (loop 5 0)

        _ =
            Debug.log "rec" (rec 3)
    in
    text "done"
