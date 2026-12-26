module K4List exposing (main)

{-| K4 (Firmiana.Mono.KnownAlt): a loop over a function that is an `if` or `case` of a few known functions. Every form must print what
Elm prints, including the order of the `Debug.log` calls.
-}


show : String -> a -> ()
show name value =
    let
        _ =
            Debug.log name value
    in
    ()


add : Int -> Int -> Int
add x acc =
    x + acc


sub : Int -> Int -> Int
sub x acc =
    acc - x


times : Int -> Int -> Int
times x acc =
    modBy 1000003 (acc * 3 + x)


logged : String -> Int -> Int -> Int
logged tag x acc =
    Debug.log tag (x + acc)


type Op
    = Add
    | Sub
    | Scale Int
    | Shift Int


opName : Op -> String
opName op =
    case op of
        Add ->
            "add"

        Sub ->
            "sub"

        Scale _ ->
            "scale"

        Shift _ ->
            "shift"


nums : Int -> List Int
nums n =
    List.range 1 n


{-| a let-bound `if` of two top level functions, used twice
-}
letTop : Bool -> List Int -> ( Int, Int )
letTop c xs =
    let
        f =
            if c then
                add

            else
                sub
    in
    ( List.foldl f 0 xs, List.foldl f 1000 xs )


{-| two lambdas, the loop inside another local function
-}
letInner : Bool -> List (List Int) -> List Int
letInner c xss =
    let
        f =
            if c then
                \x acc -> acc - x

            else
                \x acc -> x + acc
    in
    List.map (\ys -> List.foldl f 0 ys) xss


{-| lambdas that capture variables; three alternatives by an `else if` chain
-}
letCaptured : Int -> List Int -> Int
letCaptured k xs =
    let
        a =
            k * 2

        b =
            k + 7

        f =
            if k > 10 then
                \x acc -> acc + x * a

            else if k > 5 then
                \x acc -> acc + x * b

            else
                add
    in
    List.foldl f 0 xs


letMap : Int -> List Int -> List Int
letMap k xs =
    let
        g =
            if k > 3 then
                \x -> x + k

            else
                \x -> x * k
    in
    List.map g xs


{-| a `case` on a custom type, a string and an Int
-}
letCase : Op -> List Int -> Int
letCase op xs =
    let
        f =
            case op of
                Add ->
                    add

                Sub ->
                    sub

                _ ->
                    times
    in
    List.foldl f 5 xs


letString : String -> List Int -> Int
letString s xs =
    let
        f =
            case s of
                "add" ->
                    add

                "sub" ->
                    sub

                _ ->
                    times
    in
    List.foldr f 5 xs


{-| the lambdas capture what the pattern binds: the `let` form is left alone, the direct form is replayed
-}
patternLet : Op -> List Int -> Int
patternLet op xs =
    let
        f =
            case op of
                Scale k ->
                    \x acc -> acc + k * x

                Shift k ->
                    \x acc -> acc + k + x

                _ ->
                    add
    in
    List.foldl f 0 xs


patternDirect : Op -> List Int -> Int
patternDirect op xs =
    List.foldl
        (case op of
            Scale k ->
                \x acc -> acc + k * x

            Shift k ->
                \x acc -> acc + k + x

            _ ->
                add
        )
        0
        xs


direct : Bool -> List Int -> Int
direct c xs =
    List.foldl
        (if c then
            add

         else
            sub
        )
        100
        xs


{-| the order: the condition, then the other arguments, then the elements
-}
directLog : Bool -> Int -> Int
directLog c n =
    List.foldl
        (if Debug.log "condition" c then
            logged "yes"

         else
            \x acc -> Debug.log "no" (x - acc)
        )
        (Debug.log "initial" 0)
        (Debug.log "list" (nums n))


letLog : Int -> Int
letLog n =
    let
        f =
            if Debug.log "first test" (n > 100) then
                add

            else if Debug.log "second test" (n > 2) then
                sub

            else
                times

        before =
            Debug.log "between" n
    in
    List.foldl f before (Debug.log "list1" (nums n)) + List.foldl f 1 (Debug.log "list2" (nums n))


{-| a chain: both stages are choices (four alternatives together)
-}
chain : Bool -> Bool -> List Int -> Int
chain c d xs =
    let
        g =
            if c then
                \x -> x * 2

            else
                \x -> x + 1

        p =
            if d then
                \x -> modBy 3 x == 0

            else
                \x -> modBy 2 x == 0
    in
    List.sum (List.map g (List.filter p xs))


chainDirect : Bool -> List Int -> Int
chainDirect c xs =
    List.foldl add
        0
        (List.map
            (if c then
                \x -> x * 5

             else
                \x -> x - 5
            )
            xs
        )


{-| the function is also used as a value, so it still exists
-}
alsoValue : Bool -> List Int -> ( Int, Int, Int )
alsoValue c xs =
    let
        f =
            if c then
                add

            else
                sub

        fs =
            [ f, add ]
    in
    ( List.foldl f 0 xs, f 3 4, List.foldl (\h acc -> h acc 2) 10 fs )


loop : (Int -> Int -> Int) -> Int -> Int -> Int
loop f i acc =
    if i <= 0 then
        acc

    else
        loop f (i - 1) (f i acc)


run : (Int -> Int -> Int) -> Int -> Int
run f n =
    loop f n 0


userLoop : Bool -> Int -> ( Int, Int )
userLoop c n =
    let
        f =
            if c then
                add

            else
                times

        go k acc =
            if k == 0 then
                acc

            else
                go (k - 1) (List.foldl f acc (nums k))
    in
    ( run f n, go 5 0 )


record : Bool -> List Int -> { sum : Int, count : Int }
record c xs =
    let
        step =
            if c then
                \x r -> { sum = r.sum - x, count = r.count + 1 }

            else
                \x r -> { sum = r.sum + x, count = r.count + 1 }
    in
    List.foldl step { sum = 0, count = 0 } xs


{-| five alternatives: more than K4 takes
-}
many : Int -> List Int -> Int
many k xs =
    let
        f =
            case k of
                0 ->
                    add

                1 ->
                    sub

                2 ->
                    times

                3 ->
                    \x acc -> x * acc

                _ ->
                    \x _ -> x
    in
    List.foldl f 1 xs


strings : Bool -> List String -> String
strings c ws =
    let
        suffix =
            String.repeat 2 "!"

        join =
            if c then
                \w acc -> acc ++ w ++ suffix

            else
                \w acc -> w ++ suffix ++ acc
    in
    List.foldl join "" ws


{-| the other arguments are copied into the branches: a `let` and a local function in them
-}
copied : Bool -> List Int -> Int
copied c xs =
    let
        op =
            if c then
                add

            else
                sub
    in
    List.foldl op
        (List.length xs)
        (let
            k =
                3
         in
         List.map (\x -> x * k) xs
        )


{-| a copied argument with a choice of its own, used by a local function
-}
nested : Bool -> Bool -> List Int -> Int
nested c d xs =
    let
        op =
            if c then
                add

            else
                sub
    in
    List.foldl op
        (let
            f : Int -> Int -> Int
            f =
                if d then
                    add

                else
                    sub

            work =
                \k -> List.foldl f k xs
         in
         work 1 + work 2
        )
        xs


results : List ()
results =
    let
        xs =
            nums 20

        ops =
            [ Add, Sub, Scale 3, Shift 4 ]
    in
    [ show "letTop" ( letTop True xs, letTop False xs )
    , show "letInner" ( letInner True [ xs, [], [ 7 ] ], letInner False [ xs, [ 1, 2 ] ] )
    , show "letCaptured" (List.map (\k -> letCaptured k xs) [ 1, 7, 12 ])
    , show "letMap" ( letMap 2 xs, letMap 9 xs )
    , show "letCase" (List.map (\o -> ( opName o, letCase o xs )) ops)
    , show "letString" (List.map (\s -> letString s xs) [ "add", "sub", "x" ])
    , show "patternLet" (List.map (\o -> patternLet o xs) ops)
    , show "patternDirect" (List.map (\o -> patternDirect o xs) ops)
    , show "direct" ( direct True xs, direct False xs )
    , show "directLog" ( directLog True 3, directLog False 3 )
    , show "letLog" ( letLog 1, letLog 4, letLog 101 )
    , show "chain" (List.map (\( c, d ) -> chain c d xs) [ ( True, True ), ( True, False ), ( False, True ), ( False, False ) ])
    , show "chainDirect" ( chainDirect True xs, chainDirect False xs )
    , show "alsoValue" ( alsoValue True xs, alsoValue False xs )
    , show "userLoop" ( userLoop True 10, userLoop False 10 )
    , show "record" ( record True xs, record False xs )
    , show "many" (List.map (\k -> many k [ 1, 2, 3, 4 ]) [ 0, 1, 2, 3, 4 ])
    , show "strings" ( strings True [ "a", "bb", "c" ], strings False [ "a", "bb", "c" ] )
    , show "copied" ( copied True xs, copied False xs )
    , show "nested" (List.map (\( c, d ) -> nested c d xs) [ ( True, True ), ( True, False ), ( False, True ), ( False, False ) ])
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
