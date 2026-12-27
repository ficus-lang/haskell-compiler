module Slots exposing (main)

-- REV-1, attack 2: results as slots: several constructors, nested and recursive types, type arguments of every class, a result that is
-- kept and taken apart, given on whole, given on at another type argument.


type Step a
    = Done a
    | Loop Int a
    | Bad String Float
    | Stop


type Nest a
    = Deep (Step a) (Maybe (Step a))
    | Flat ( Int, a )
    | Fun (Int -> Step a)


type Tree
    = Leaf
    | Node Tree Int Tree


type Ph a b
    = L a
    | R b
    | P a b


type Fl
    = Fl Float Bool Char Int
    | Gl Bool Bool Float
    | Hl


log : String -> a -> a
log =
    Debug.log


pick : Int -> List a -> a -> a
pick n xs d =
    case xs of
        [] -> d
        x :: r -> if n <= 0 then x else pick (n - 1) r d


steps : String -> List (Int -> Step String)
steps s =
    [ \n -> if n > 2 then Done s else Loop (n + 1) (s ++ s)
    , \n -> Bad s (toFloat n / 3)
    , \_ -> Stop
    , \n -> if n == 0 then Stop else if n == 1 then Done (String.fromInt n) else Bad "z" 0.5
    ]


run : (Int -> Step a) -> Int -> Int -> ( Int, Step a )
run f fuel n =
    case f n of
        Loop m _ -> if fuel > 0 then run f (fuel - 1) m else ( m, Stop )
        other_ -> ( n, other_ )


keep : (Int -> Step String) -> Int -> ( Step String, String, List (Step String) )
keep f n =
    let
        r = f n
    in
    case r of
        Done s -> ( r, s, [ r, r ] )
        Loop _ s -> ( Loop 0 s, s ++ "k", [ r ] )
        Bad s _ -> ( r, s, [] )
        Stop -> ( r, "", [ r, f (n + 1) ] )


other : (Int -> Step a) -> Int -> Step (List a)
other f n =
    case f n of
        Done x -> Done [ x, x ]
        Loop k x -> if k > 1 then other f (n + k + 2) else Loop k [ x ]
        Bad s d -> Bad s d
        Stop -> Stop


mapS : (a -> b) -> (Int -> Step a) -> Int -> Step b
mapS g f n =
    case f n of
        Done x -> Done (g x)
        Loop k x -> Loop k (g x)
        Bad s d -> Bad s d
        Stop -> Stop


thenS : (Int -> Step a) -> (a -> Int -> Step b) -> Int -> Step b
thenS f g n =
    case f n of
        Done x -> g x n
        Loop k x -> g x k
        Bad s d -> Bad s d
        Stop -> Stop


orElse : (Int -> Step a) -> (Int -> Step a) -> Int -> Step a
orElse f g n =
    case f n of
        Stop -> g n
        Bad _ _ -> g (n + 1)
        found -> found


nests : List (Int -> Nest ( Int, String ))
nests =
    [ \n -> Deep (Done ( n, "d" )) Nothing
    , \n -> Deep Stop (Just (Loop n ( n, "x" )))
    , \n -> Flat ( n, ( n + 1, "f" ) )
    , \n -> Fun (\k -> if k > n then Done ( k, "g" ) else Bad "bad" 2)
    ]


useN : (Int -> Nest ( Int, String )) -> Int -> String
useN f n =
    case f n of
        Deep (Done ( a, s )) _ -> "dd" ++ String.fromInt a ++ s
        Deep _ (Just (Loop k ( _, s ))) -> "dl" ++ String.fromInt k ++ s
        Deep _ _ -> "d_"
        Flat ( a, ( b, s ) ) -> String.fromInt (a + b) ++ s
        Fun g ->
            case g 2 of
                Done ( a, s ) -> "fd" ++ String.fromInt a ++ s
                _ -> "f_"


walk : Tree -> Int -> Maybe ( Int, Tree )
walk t n =
    case t of
        Leaf -> Nothing
        Node l x r ->
            if n < x then
                case walk l n of
                    Just ( y, l1 ) -> Just ( y, Node l1 x r )
                    Nothing -> Just ( x, r )
            else
                case walk r n of
                    Nothing -> Nothing
                    Just ( y, r1 ) -> Just ( y + 1, Node l (x + 1) r1 )


insert : Int -> Tree -> Tree
insert n t =
    case t of
        Leaf -> Node Leaf n Leaf
        Node l x r -> if n < x then Node (insert n l) x r else Node l x (insert n r)


trees : List (Int -> Tree)
trees =
    [ \n -> List.foldl insert Leaf [ 5, n, 8, 1, 9 ], \_ -> Leaf, \n -> Node Leaf n Leaf ]


useTree : (Int -> Tree) -> Int -> List Int
useTree f n =
    case f n of
        Leaf -> []
        Node l x r -> x :: useTree (\_ -> l) 0 ++ useTree (always r) 0


phs : List (Int -> Ph ( Int, Float ) (Maybe String))
phs =
    [ \n -> L ( n, 1.5 ), \n -> R (if n > 1 then Just "r" else Nothing), \n -> P ( n, 2 ) (Just (String.fromInt n)) ]


swap : (Int -> Ph a b) -> Int -> Ph b a
swap f n =
    case f n of
        L a -> R a
        R b -> L b
        P a b -> P b a


fls : List (Int -> Fl)
fls =
    [ \n -> Fl (toFloat n * 0.1) (n > 1) (Char.fromCode (65 + n)) n, \n -> Gl (n == 1) True (1 / toFloat (n + 1)), \_ -> Hl, \_ -> Fl 0.25 False '😀' -5 ]


useF : (Int -> Fl) -> Int -> String
useF f n =
    case f n of
        Fl a b c d -> String.fromFloat a ++ (if b then "T" else "F") ++ String.fromChar c ++ String.fromInt d
        Gl a b c -> (if a && b then "&" else "|") ++ String.fromFloat c
        Hl -> "hl"


res : Int -> (Int -> Result String Int) -> (Int -> Result String (List Int)) -> Result String (List Int)
res n f g =
    f n
        |> Result.andThen g
        |> Result.map (\xs -> n :: xs)
        |> Result.andThen (\xs -> if List.length xs > 2 then Err "long" else Ok xs)


list3 : Int -> List String
list3 n =
    List.repeat n "ab"


firstTwo : (Int -> List String) -> Int -> String
firstTwo f n =
    case f n of
        [] -> "nil"
        a :: b :: _ -> a ++ b
        [ a ] -> a


go : Int -> ()
go n =
    let
        ss = steps (String.fromInt n)
        _ = log "run" (List.map (\f -> run f 5 n) ss)
        _ = log "keep" (List.map (\f -> keep f n) ss)
        _ = log "other" (List.map (\f -> ( other f n, other (other f) n )) ss)
        _ = log "map" (List.map (\f -> ( mapS String.length f n, mapS (\s -> ( s, s )) f n, mapS (\s -> ( String.length s, 1.5 )) (mapS (\s -> s ++ s) f) n )) ss)
        _ = log "then" (List.concatMap (\f -> List.map (\g -> thenS f (\s k -> if k > 3 then Done ( s, k ) else mapS (\u -> ( u, k )) g k) n) ss) ss)
        _ = log "orElse" (List.concatMap (\f -> List.map (\g -> orElse f (orElse g f) n) ss) ss)
        _ = log "nests" (List.map (\f -> ( useN f n, useN f 0 )) nests)
        t = pick 0 trees (\_ -> Leaf) n
        _ = log "walk" (List.map (walk t) [ 0, 3, 8, 20 ])
        _ = log "tree" (List.map (\f -> useTree f n) trees)
        _ = log "swap" (List.map (\f -> ( swap f n, swap (swap f) n )) phs)
        _ = log "fl" (List.map (\f -> ( useF f n, f n )) fls)
        _ = log "res" (List.map (\( f, g ) -> res n f g) [ ( Ok, \x -> Ok [ x ] ), ( \_ -> Err "e", \_ -> Ok [] ), ( \x -> if x > 1 then Ok 5 else Err "s", \x -> Ok (List.range 1 x) ) ])
        _ = log "lists" (List.map (\f -> firstTwo f n) [ list3, \_ -> [], \k -> [ String.fromInt k ] ])
    in
    ()


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = List.map go [ 0, 1, 2, 3 ] in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
