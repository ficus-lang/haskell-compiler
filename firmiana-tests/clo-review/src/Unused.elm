module Unused exposing (main)

-- REV-1, attack 3: arguments that no branch uses, of every class, with and without a call in them


type alias R =
    { a : List Int, b : String }


type Big
    = X Int
    | Y String
    | Z


log : String -> a -> a
log =
    Debug.log


parse : Int -> Maybe Int
parse n =
    if n > 2 then Just (n * 2) else Nothing


rs : Int -> Maybe R
rs n =
    if n > 1 then Just { a = [ n ], b = String.fromInt n } else Nothing


un : a -> Maybe b -> b -> b
un _ m d =
    case m of
        Just x -> x
        Nothing -> d


un2 : a -> c -> Maybe b -> Int
un2 _ _ m =
    case m of
        Just _ -> 1
        Nothing -> 0


some : (a -> b) -> a -> Maybe c -> Maybe b
some f a m =
    case m of
        Just _ -> Just (f a)
        Nothing -> Nothing


big : Int -> Big
big n =
    if n > 2 then X n else if n > 1 then Y (String.fromInt n) else Z


rep : (Int -> r) -> (String -> r) -> r -> Big -> r
rep f g z b =
    case b of
        X n -> f n
        Y s -> g s
        Z -> z


mk : Int -> R
mk n =
    { a = List.range 0 n, b = "m" }


go : Int -> ()
go n =
    let
        _ = log "1" (un (log "x" [ n ]) (parse n) 0)
        _ = log "2" (un (log "r" (mk n)) (rs n) { a = [], b = "" })
        _ = log "3" (un ( mk n, [ n ] ) (rs (n + 1)) (mk 0))
        _ = log "4" (un2 (log "s" (String.repeat n "q")) (mk n) (rs n))
        _ = log "5" (un2 (\k -> k + n) (Just (mk n)) (parse n))
        _ = log "6" (some (\r -> { r | a = n :: r.a }) (mk n) (parse n))
        _ = log "7" (some mk (log "n" n) (rs n))
        _ = log "8" (rep (\k -> mk k) (\s -> { a = [], b = s }) (log "z" (mk 1)) (big n))
        _ = log "9" (rep String.fromInt identity (log "zz" (String.repeat 2 "z")) (big n))
        _ = log "10" (rep mk (\s -> { a = [ n ], b = s ++ s }) (mk n) (big n)).b
        _ = log "11" (Maybe.map .a (rs n) |> Maybe.map (List.map negate) |> Maybe.withDefault (log "w" [ 0 ]))
        _ = log "12" (Maybe.andThen (\r -> if r.b == "3" then Nothing else Just { r | b = r.b ++ "!" }) (rs n) |> Maybe.map (\r -> ( r, r.b )))
    in
    ()


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = List.map go [ 1, 2, 3 ] in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
