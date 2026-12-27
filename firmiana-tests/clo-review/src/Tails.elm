module Tails exposing (main)

-- CLO-FIX1, finding 2: results of 8 to 64 bytes from calls of function values in tail position: a jump through the typed entry, the closure
-- kept by somebody else or by nobody, no typed entry (partial application), helper functions at the end of the chain, loops, a call before a drop
-- (`identity chain`: Elm shares the variables of a tail loop between the closures of its steps)


type Out
    = Out Int (List Int) String
    | Err String
    | None


type Small
    = Small Int
    | Nil


type Wide
    = Wide Int Float Char (List Int) String Int Bool
    | Thin


type alias Rec =
    { a : Int, b : String, c : Float, d : List Int }


andThen : (Int -> Out) -> (Int -> Out) -> Int -> Out
andThen k f n =
    if modBy 5 n == 4 then Err "four" else if modBy 2 n == 0 then k (n + 1) else f (n + 2)


helper : (Int -> Out) -> List Int -> Out
helper k l =
    case l of
        [] ->
            None

        x :: rest ->
            if x > 3 then k (x + List.length rest) else helper2 k rest x


helper2 : (Int -> Out) -> List Int -> Int -> Out
helper2 k l x =
    if List.length l > 5 then helper k (List.drop 1 l) else if x == 2 then Out x l "helper2" else k x


loop : (Int -> Out) -> Int -> List Int -> Out
loop k n acc =
    if n <= 0 then k (List.sum acc) else loop k (n - 1) (n :: acc)


smallK : (Int -> Small) -> Int -> Small
smallK k n =
    if n > 10 then Nil else k (n + 1)


wideK : (Int -> Float -> Wide) -> Int -> Wide
wideK k n =
    if n == 7 then Thin else k n (toFloat n / 4)


recK : (Int -> Rec) -> Int -> Rec
recK k n =
    if n < 0 then { a = n, b = "neg", c = 0.5, d = [] } else k (n * 2)


tupK : (Int -> ( Int, String, List Int )) -> List Int -> ( Int, String, List Int )
tupK k l =
    case l of
        x :: _ ->
            k x

        [] ->
            ( 0, "empty", l )


add3 : Int -> String -> Int -> Out
add3 a s b =
    Out (a + b) [ a, b ] s


chain : Int -> (Int -> Out) -> Int -> Out
chain n k =
    if n <= 0 then k else identity chain (n - 1) (if modBy 3 n == 0 then andThen k (\x -> Out x [ n ] "end") else (\x -> k (x + n)))


recChain : Int -> (Int -> Rec) -> Int -> Rec
recChain n k =
    if n <= 0 then k else identity recChain (n - 1) (\x -> recK k (modBy 1000 (x + n)))


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    ns =
                        List.range 0 9

                    shared =
                        \x -> Out x ns "shared"

                    partial =
                        add3 100 "partial"

                    _ =
                        Debug.log "andThen" (List.map (andThen shared partial) ns)

                    _ =
                        Debug.log "helper" (List.map (\n -> helper (if n > 4 then shared else partial) (List.range n 8)) ns)

                    _ =
                        Debug.log "loop" [ loop shared 5 [], loop partial 6 [], loop (\x -> Out x [] (String.fromInt x)) 7 [ 1 ] ]

                    _ =
                        Debug.log "small" (List.map (smallK (\x -> if x == 3 then Nil else Small (x * List.length ns))) (ns ++ [ 11 ]))

                    _ =
                        Debug.log "wide" (List.map (wideK (\n f -> Wide n f 'c' ns "wide" (n * n) (n > 3))) ns)

                    _ =
                        Debug.log "rec" (List.map (recK (\n -> { a = n, b = String.fromInt n, c = toFloat n / 8, d = List.take n ns })) (-1 :: ns))

                    _ =
                        Debug.log "tup" (List.map (tupK (\x -> ( x, "tup", x :: ns ))) [ [], [ 3 ], ns ])

                    _ =
                        Debug.log "chain" (List.map (\n -> chain n shared n) [ 0, 1, 2, 3, 10, 400 ])

                    _ =
                        Debug.log "recChain" (List.map (\n -> recChain n (\x -> { a = x, b = "end", c = 1.5, d = [ n ] }) n) [ 0, 1, 50, 400 ])
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
