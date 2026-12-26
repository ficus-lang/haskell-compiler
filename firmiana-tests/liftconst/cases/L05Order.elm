module Main exposing (main)

-- The order of initialisation. A lifted value that reads top level values goes after them, also when they are defined later in the
-- file; a value whose initialisation calls a function with a lifted site comes after that value. A value that reaches the function
-- whose constant reads that value (a cycle through a function) is refused ("order").
-- LIFT author/project:Main.kids
-- LIFT author/project:Main.decorate
-- REFUSE author/project:Main.children order


type Node
    = Node String (() -> List Node)


root : Node
root =
    Node "root" children


children : () -> List Node
children _ =
    [ root, Node "leaf" noKids ]


noKids : () -> List Node
noKids _ =
    []


kids : () -> List Node
kids _ =
    [ leafA, Node "c" noKids ]


leafA : Node
leafA =
    Node "a" noKids


leafB : Node
leafB =
    Node "b" kids


decorate : String -> List String
decorate s =
    s :: [ early, late ]


early : String
early =
    "early"


computed : List String
computed =
    decorate "computed" ++ decorate "again"


late : String
late =
    "late" ++ String.fromInt 2


names : Int -> Node -> List String
names depth (Node n f) =
    if depth <= 0 then
        [ n ]

    else
        n :: List.concatMap (names (depth - 1)) (f ())


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "root" (names 3 root)

                    _ =
                        Debug.log "leafB" (names 3 leafB)

                    _ =
                        Debug.log "computed" computed
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
