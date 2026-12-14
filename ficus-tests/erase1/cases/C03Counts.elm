module Main exposing (main)

-- The class of the field decides about counts: scalars have none, a closure or an object one, a struct one for each reference.
-- Values used once, twice, not at all, kept, updated in place and shared.
-- MUTATE
-- ERASED Num Text Fn Env Stack Tree Both


type Num
    = Num Int


type Text
    = Text String


type Fn
    = Fn (String -> String)


type Env
    = Env { name : String, parts : List String, depth : Int, more : Maybe Env }


type Stack a
    = Stack (List a)


type Tree
    = Tree (Maybe { left : Tree, key : Int, right : Tree })


type Both
    = Both ( Text, Fn )


push : a -> Stack a -> Stack a
push a (Stack xs) =
    Stack (a :: xs)


pop : Stack a -> Maybe ( a, Stack a )
pop (Stack xs) =
    case xs of
        [] ->
            Nothing

        x :: rest ->
            Just ( x, Stack rest )


drain : Stack a -> List a -> List a
drain stack acc =
    case pop stack of
        Nothing ->
            acc

        Just ( x, rest ) ->
            drain rest (x :: acc)


enter : String -> Env -> Env
enter part (Env env) =
    Env { env | parts = part :: env.parts, depth = env.depth + 1, more = Just (Env env) }


describe : Env -> String
describe (Env { name, parts, depth, more }) =
    name
        ++ String.fromInt depth
        ++ String.concat parts
        ++ (case more of
                Nothing ->
                    "."

                Just inner ->
                    "<" ++ describe inner
           )


insert : Int -> Tree -> Tree
insert k ((Tree t) as whole) =
    case t of
        Nothing ->
            Tree (Just { left = Tree Nothing, key = k, right = Tree Nothing })

        Just node ->
            if k < node.key then
                Tree (Just { node | left = insert k node.left })

            else if k > node.key then
                Tree (Just { node | right = insert k node.right })

            else
                whole


toList : Tree -> List Int
toList (Tree t) =
    case t of
        Nothing ->
            []

        Just { left, key, right } ->
            toList left ++ key :: toList right


run : Fn -> String -> String
run (Fn f) s =
    f s


compose : Fn -> Fn -> Fn
compose (Fn f) (Fn g) =
    Fn (f >> g)


use : Both -> ( Text, Both )
use ((Both ( Text t, fn )) as b) =
    ( Text (run fn t), b )


unused : Text -> Int
unused (Text _) =
    1


out : List String
out =
    let
        (Text shared) =
            Text (String.repeat 3 "ab")

        fn =
            List.foldl (\n acc -> compose acc (Fn (\s -> s ++ String.fromInt n ++ shared))) (Fn identity) [ 1, 2, 3 ]

        env =
            Env { name = "top", parts = [], depth = 0, more = Nothing }

        inner =
            enter "b" (enter "a" env)

        tree =
            List.foldl insert (Tree Nothing) [ 5, 2, 8, 1, 9, 3, 5, 7 ]

        both =
            Both ( Text "start", fn )

        ( Text once, again ) =
            use both

        ( Text second, _ ) =
            use again
    in
    [ shared
    , run fn "x"
    , run fn (run fn "y")
    , describe inner
    , describe env
    , describe (enter "c" inner)
    , Debug.toString (drain (push 3 (push 2 (push 1 (Stack [])))) [])
    , String.concat (drain (List.foldl push (Stack []) [ "p", "q", "r" ]) [])
    , Debug.toString (toList tree)
    , Debug.toString (toList (insert 4 tree))
    , Debug.toString (tree == insert 5 tree)
    , once
    , second
    , String.fromInt (unused (Text ("gone" ++ once)))
    , Debug.toString (List.map (\(Num n) -> Num (n * n)) [ Num 1, Num 2, Num 3 ])
    ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        List.map (Debug.log "out") out
                in
                ( (), Cmd.none )
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
