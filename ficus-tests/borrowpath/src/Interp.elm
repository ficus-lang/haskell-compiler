module Interp exposing (main)

-- PERF-borrow: a small interpreter (docs/notes/PERF-BORROW.md section 2): the environment is looked up at each variable

import Dict exposing (Dict)
import Platform




type Expr
    = Lit Value
    | Var String
    | Add Expr Expr
    | Let String Expr Expr
    | If Expr Expr Expr


type Value
    = IntV Int
    | ListV (List Int)


eval : Dict String Value -> Expr -> Value
eval env e =
    case e of
        Lit v ->
            v

        Var n ->
            Maybe.withDefault (IntV 0) (Dict.get n env)

        Add a b ->
            add (eval env a) (eval env b)

        Let n a b ->
            eval (Dict.insert n (eval env a) env) b

        If c a b ->
            if eval env c == IntV 0 then
                eval env b

            else
                eval env a


add : Value -> Value -> Value
add a b =
    case ( a, b ) of
        ( IntV x, IntV y ) ->
            IntV (modBy 1000003 (x * 31 + y))

        _ ->
            a


tree : Int -> Int -> Expr
tree d s =
    if d == 0 then
        if modBy 3 s == 0 then
            Lit (IntV s)

        else
            Var ("x" ++ String.fromInt (modBy 20 s))

    else if modBy 7 d == 0 then
        Let ("x" ++ String.fromInt (modBy 20 s)) (tree (d - 3) (s + 1)) (tree (d - 1) (s * 3))

    else if modBy 5 d == 0 then
        If (tree (d - 2) (s + 2)) (tree (d - 1) (s * 5 + 1)) (tree (d - 1) (s + 7))

    else
        Add (tree (d - 1) (2 * s)) (tree (d - 1) (2 * s + 1))


loop : Int -> Int -> Dict String Value -> Expr -> Int
loop i acc env e =
    if i == 0 then
        acc

    else
        case eval env e of
            IntV v ->
                loop (i - 1) (acc + v) env e

            ListV _ ->
                acc


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    env =
                        Dict.fromList (List.map (\i -> ( "x" ++ String.fromInt i, IntV i )) (List.range 0 19))

                    _ =
                        Debug.log "eval" (loop 20 0 env (tree 10 1))
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
