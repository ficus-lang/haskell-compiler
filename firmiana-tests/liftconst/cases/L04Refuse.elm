module Main exposing (main)

-- Closed expressions that are not total and cheap stay where they are: a crash on a path never taken, a log, recursion, real work,
-- modBy (crashes on 0), == at a non-scalar type, a kernel not in the list, too much work. Output and log order equal Elm's.
-- REFUSE author/project:Main.useTodo Debug.todo
-- REFUSE author/project:Main.useLog Debug.log
-- LIFT author/project:Main.useLog
-- REFUSE author/project:Main.useRec recursion
-- REFUSE author/project:Main.useWork List
-- REFUSE author/project:Main.useMod modBy
-- REFUSE author/project:Main.useEq Basics.eq
-- REFUSE author/project:Main.useKernel String.fromInt
-- REFUSE author/project:Main.useBig work over
-- NOLIFT author/project:Main.useTodo
-- NOLIFT author/project:Main.useRec


pick : Bool -> List Int
pick b =
    if b then
        [ 1, 2 ]

    else
        Debug.todo "never taken"


useTodo : Int -> ( Int, List Int )
useTodo k =
    ( k, pick True )


useLog : Int -> List Int
useLog k =
    Debug.log "logged" [ k ] ++ Debug.log "constant" [ 1, 2 ]


countdown : Int -> List Int
countdown n =
    if n <= 0 then
        []

    else
        n :: countdown (n - 1)


useRec : Int -> ( Int, List Int )
useRec k =
    ( k, countdown 4 )


useWork : Int -> ( Int, List Int )
useWork k =
    ( k, List.map (\x -> x * 2) [ 1, 2, 3 ] )


useMod : Int -> ( Int, List Int )
useMod k =
    ( k, [ modBy 3 7 ] )


useEq : Int -> ( Int, List Bool )
useEq k =
    ( k, [ ( 1, "a" ) == ( 1, "a" ) ] )


useKernel : Int -> ( Int, List String )
useKernel k =
    ( k, [ String.fromInt 42 ] )


b0 : Int -> List Int
b0 x =
    [ x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x, x ]


b1 : Int -> ( List Int, List Int )
b1 x =
    ( b0 x, b0 (x + 1) )


b2 : Int -> ( ( List Int, List Int ), ( List Int, List Int ) )
b2 x =
    ( b1 x, b1 (x + 2) )


b3 : Int -> ( ( ( List Int, List Int ), ( List Int, List Int ) ), ( ( List Int, List Int ), ( List Int, List Int ) ) )
b3 x =
    ( b2 x, b2 (x + 4) )


useBig : Int -> List ( ( ( List Int, List Int ), ( List Int, List Int ) ), ( ( List Int, List Int ), ( List Int, List Int ) ) )
useBig k =
    if k > 0 then
        [ b3 1 ]

    else
        []


sizes : List ( ( ( List Int, List Int ), ( List Int, List Int ) ), ( ( List Int, List Int ), ( List Int, List Int ) ) ) -> Int
sizes l =
    List.sum (List.map (\( ( ( a, b ), ( c, d ) ), ( ( e, f ), ( g, h ) ) ) -> List.sum (List.map List.sum [ a, b, c, d, e, f, g, h ])) l)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "todo" (useTodo 1)

                    _ =
                        Debug.log "log" ( useLog 1, useLog 2 )

                    _ =
                        Debug.log "rec" (useRec 1)

                    _ =
                        Debug.log "work" (useWork 1)

                    _ =
                        Debug.log "mod" (useMod 1)

                    _ =
                        Debug.log "eq" (useEq 1)

                    _ =
                        Debug.log "kernel" (useKernel 1)

                    _ =
                        Debug.log "big" (sizes (useBig 1))
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
