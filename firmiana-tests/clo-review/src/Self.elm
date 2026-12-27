module Self exposing (main)

-- REV-1, attack 4: closures that reach themselves (through a type, a lazy record, a local recursive function), closures that take themselves as
-- an argument, and results that hold the closure that made them.


type Gen a
    = Gen a (() -> Gen a)
    | End


type Parser a
    = Parser (List Int -> Res a)


type Res a
    = Good a (List Int) Bool
    | Bad Int String


log : String -> a -> a
log =
    Debug.log


from : Int -> List Int -> Gen (List Int)
from n xs =
    if n > 12 then End else Gen (n :: xs) (\_ -> from (n + 3) (List.take 3 (n :: xs)))


takeG : Int -> Gen a -> List a
takeG k g =
    case g of
        Gen x next -> if k <= 0 then [ x ] else x :: takeG (k - 1) (next ())
        End -> []


zipG : (a -> b -> c) -> Gen a -> Gen b -> Gen c
zipG f a b =
    case a of
        Gen x n ->
            case b of
                Gen y m -> Gen (f x y) (\u -> zipG f (n u) (m u))
                End -> End
        End -> End


cycle : List a -> Gen a
cycle xs =
    let
        go ys =
            case ys of
                [] -> if List.isEmpty xs then End else go xs
                y :: rest -> Gen y (\_ -> go rest)
    in
    go xs


item : (Int -> Bool) -> Parser Int
item ok =
    Parser
        (\s ->
            case s of
                x :: rest -> if ok x then Good x rest True else Bad x "item"
                [] -> Bad 0 "end"
        )


run : Parser a -> List Int -> Res a
run (Parser p) s =
    p s


andThen : (a -> Parser b) -> Parser a -> Parser b
andThen f (Parser p) =
    Parser
        (\s ->
            case p s of
                Good a rest c ->
                    case run (f a) rest of
                        Good b rest2 d -> Good b rest2 (c || d)
                        Bad n e -> Bad (n + 100) e
                Bad n e -> Bad n e
        )


map : (a -> b) -> Parser a -> Parser b
map f (Parser p) =
    Parser
        (\s ->
            case p s of
                Good a rest c -> Good (f a) rest c
                Bad n e -> Bad n e
        )


or : Parser a -> Parser a -> Parser a
or (Parser p) (Parser q) =
    Parser
        (\s ->
            case p s of
                Bad _ _ -> q s
                found -> found
        )


succeed : a -> Parser a
succeed a =
    Parser (\s -> Good a s False)


many : Parser a -> Parser (List a)
many p =
    or (p |> andThen (\x -> many p |> map (\xs -> x :: xs))) (succeed [])


lazy : (() -> Parser a) -> Parser a
lazy t =
    Parser (\s -> run (t ()) s)


nest : () -> Parser ( Int, List Int )
nest _ =
    or
        (item ((==) 0) |> andThen (\_ -> lazy nest) |> andThen (\( d, xs ) -> item ((==) 9) |> map (\e -> ( d + 1, e :: xs ))))
        (many (item (\x -> x > 0 && x < 9)) |> map (\xs -> ( 0, xs )))


omega : (Int -> (Int -> Maybe Int) -> Maybe Int) -> Int -> Maybe Int
omega f n =
    f n (\k -> if k <= 0 then Nothing else omega f (k - 1))


type U
    = U (U -> Int -> List Int)


selfApply : U -> Int -> List Int
selfApply (U f) n =
    f (U f) n


count : List Int -> U -> Int -> List Int
count base u n =
    if n <= 0 then base else n :: selfApply u (n - 1)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ = log "gen" (takeG 6 (from 1 [ 7 ]), takeG 5 (zipG (\a b -> ( a, b, List.length a )) (from 0 []) (cycle [ "a", "b" ])))
                    _ = log "cyc" (takeG 6 (zipG Tuple.pair (cycle [ 1, 2, 3 ]) (cycle [ Just 1.5, Nothing ])))
                    _ = log "nest" (List.map (run (nest ())) [ [ 0, 0, 1, 2, 9, 9, 5 ], [ 0, 3, 8 ], [], [ 4, 0 ] ])
                    _ = log "many" (run (many (item (\x -> x < 5)) |> andThen (\xs -> or (item (\x -> x == List.length xs)) (succeed -1) |> map (\y -> ( y, xs )))) [ 1, 2, 3, 6, 4 ])
                    _ = log "omega" (List.map (omega (\n k -> if n == 3 then Just 33 else k n |> Maybe.map ((+) n))) [ 2, 5, 9 ])
                    _ = log "self" (selfApply (U (count [ 0, 0 ])) 5)
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
