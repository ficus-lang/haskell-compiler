module Main exposing (main)
import Html exposing (text)

f : Int -> ( String, Int, Float )
f n =
    let
        ( h, _ ) =
            (\big ->
                let
                    go i xs =
                        case xs of
                            [] -> big
                            x :: rest -> if i > 0 && x < big then go (i - 1) rest else x
                in
                ( \a -> go n [ a, big ], n )
            )
                |> (\mkk -> ( \b a -> Tuple.first (mkk b) a, n ))
    in
    ( h "m" "a", h 5 n, h 0.5 2.25 )
main = let _ = Debug.log "d2" (f 3) in text "done"
