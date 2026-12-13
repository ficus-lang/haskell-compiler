module Main exposing (main)

-- Parsers made of combinators with constant arguments, inside functions and lambdas: built once.
-- LIFT author/project:Main.step
-- LIFT author/project:Main.factorTail
-- FEWER

import Parser exposing ((|.), (|=), Parser, Step(..), andThen, int, keyword, lazy, loop, oneOf, run, spaces, succeed, symbol)


type Expr
    = Num Int
    | Add Expr Expr
    | Mul Expr Expr
    | Neg Expr


atom : Parser Expr
atom =
    oneOf
        [ Parser.map Num int
        , succeed Neg |. symbol "-" |= lazy (\_ -> atom)
        , succeed identity |. symbol "(" |. spaces |= lazy (\_ -> expr) |. spaces |. symbol ")"
        , succeed (Num 0) |. keyword "zero"
        ]


factor : Parser Expr
factor =
    atom |> andThen (\a -> loop a factorTail)


factorTail : Expr -> Parser (Step Expr Expr)
factorTail acc =
    oneOf
        [ succeed (\r -> Loop (Mul acc r)) |. Parser.backtrackable spaces |. symbol "*" |. spaces |= atom
        , succeed (Done acc)
        ]


expr : Parser Expr
expr =
    factor |> andThen (\t -> loop t step)


step : Expr -> Parser (Step Expr Expr)
step acc =
    oneOf
        [ succeed (\r -> Loop (Add acc r)) |. Parser.backtrackable spaces |. symbol "+" |. spaces |= factor
        , succeed (Done acc)
        ]


eval : Expr -> Int
eval e =
    case e of
        Num n ->
            n

        Add a b ->
            eval a + eval b

        Mul a b ->
            eval a * eval b

        Neg a ->
            negate (eval a)


inputs : List String
inputs =
    [ "1+2*3", "(1 + 2) * 3", "-4 * (2+zero) + 7", "2*2*2*2*2 + 1", "1 + + 2", "((3))", "10 * -1 + 3 * 4 * 5" ]


many : Int -> Int -> Int
many n acc =
    if n <= 0 then
        acc

    else
        many (n - 1) (acc + List.foldl (\s a -> a + Result.withDefault -1 (Result.map eval (run expr s))) 0 inputs)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        List.map (\s -> Debug.log s (Result.map eval (run expr s))) inputs

                    _ =
                        Debug.log "many" (many 200 0)
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
