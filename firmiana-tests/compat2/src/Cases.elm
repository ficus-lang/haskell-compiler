module Cases exposing (results)

{-| COMPAT-2 (#1813 #2268 #2017 #2221): functions made inside a tail call loop capture the values of their own iteration.
Elm 0.19.3's JavaScript gets the first eight wrong; C, WebAssembly and Firmiana's JavaScript give these lines.
-}


results : List String
results =
    [ line "captured argument" (List.map run (loop 3 []))
    , line "pattern variable" (List.map run (make [ 1, 2, 3 ] []))
    , "continuation: " ++ yesNo (windDown 5 (\v -> v == 0))
    , "cps factorial: " ++ String.fromInt (factorial 6 identity)
    , line "pattern and let" (List.map run (pairs [ ( 1, 10 ), ( 2, 20 ), ( 3, 30 ) ] []))
    , line "recursive local" (List.map (\f -> f 2) (recursive 3 []))
    , line "mutual local" (List.map (\f -> f 3) (mutual 3 []))
    , line "local loop" (List.map run (local 3))
    , line "nested loops" (List.map run (outer 2 []))
    , line "eleven arguments, partial application used twice" (twice (eleven 100 0 0 0 0 0 0 0 0 3))
    , line "beside a mutual recursion" (List.map run (ping 3 []))
    , "used at once: " ++ String.fromInt (sums 3 0)
    , line "unchanged argument" (List.map run (same 7 3 []))
    , "long: " ++ String.fromInt (List.length (loop 100000 []))
    ]


line : String -> List Int -> String
line name values =
    name ++ ": " ++ String.join "," (List.map String.fromInt values)


yesNo : Bool -> String
yesNo b =
    if b then
        "yes"

    else
        "no"


run : (() -> Int) -> Int
run f =
    f ()


loop : Int -> List (() -> Int) -> List (() -> Int)
loop n list =
    if n <= 0 then
        list

    else
        loop (n - 1) ((\() -> n) :: list)


make : List Int -> List (() -> Int) -> List (() -> Int)
make list accum =
    case list of
        item :: items ->
            make items ((\_ -> item) :: accum)

        _ ->
            accum


windDown : Int -> (Int -> Bool) -> Bool
windDown value continuation =
    if value > 0 then
        windDown (value - 1) (\newValue -> continuation newValue)

    else
        continuation value


factorial : Int -> (Int -> a) -> a
factorial value cont =
    case value of
        1 ->
            cont 1

        _ ->
            factorial (value - 1) (\result -> cont (result * value))


pairs : List ( Int, Int ) -> List (() -> Int) -> List (() -> Int)
pairs list accum =
    case list of
        ( a, b ) :: rest ->
            let
                sum =
                    a + b
            in
            pairs rest ((\() -> sum * 100 + a) :: accum)

        [] ->
            accum


recursive : Int -> List (Int -> Int) -> List (Int -> Int)
recursive n accum =
    if n <= 0 then
        accum

    else
        let
            step k =
                if k <= 0 then
                    n * 100

                else
                    step (k - 1)
        in
        recursive (n - 1) (step :: accum)


mutual : Int -> List (Int -> Int) -> List (Int -> Int)
mutual n accum =
    if n <= 0 then
        accum

    else
        let
            isEven k =
                if k == 0 then
                    n * 2

                else
                    isOdd (k - 1)

            isOdd k =
                if k == 0 then
                    n * 2 + 1

                else
                    isEven (k - 1)
        in
        mutual (n - 1) (isEven :: accum)


local : Int -> List (() -> Int)
local limit =
    let
        go i accum =
            if i >= limit then
                accum

            else
                let
                    square =
                        i * i
                in
                go (i + 1) ((\() -> square + limit) :: accum)
    in
    go 0 []


outer : Int -> List (() -> Int) -> List (() -> Int)
outer i accum =
    if i <= 0 then
        accum

    else
        let
            inner j found =
                if j <= 0 then
                    found

                else
                    inner (j - 1) ((\() -> i * 10 + j) :: found)
        in
        outer (i - 1) (inner 2 [] ++ accum)


eleven : Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> List (() -> Int) -> List (() -> Int)
eleven a b c d e f g h i n accum =
    if n <= 0 then
        accum

    else
        eleven a b c d e f g h i (n - 1) ((\() -> n + a) :: accum)


twice : (List (() -> Int) -> List (() -> Int)) -> List Int
twice f =
    List.map run (f []) ++ List.map run (f [])


ping : Int -> List (() -> Int) -> List (() -> Int)
ping n accum =
    if n <= 0 then
        pong accum

    else
        ping (n - 1) ((\() -> n) :: accum)


pong : List (() -> Int) -> List (() -> Int)
pong accum =
    if List.length accum > 100 then
        ping 0 accum

    else
        accum


sums : Int -> Int -> Int
sums n total =
    if n <= 0 then
        total

    else
        sums (n - 1) (total + List.sum (List.map (\x -> x * n) [ 1, 2 ]))


same : Int -> Int -> List (() -> Int) -> List (() -> Int)
same k n accum =
    if n <= 0 then
        accum

    else
        same k (n - 1) ((\() -> k) :: accum)
