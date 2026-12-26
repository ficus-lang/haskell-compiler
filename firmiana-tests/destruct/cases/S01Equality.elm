module Main exposing (main)

import Html exposing (text)


-- `==`, `compare`, Debug.toString and List.member on the right hand side: the variable of the name needs its exact type


direct : Int -> ( Bool, Bool, Bool )
direct n =
    let
        ( same, _ ) =
            ( \a b -> a == b, n )
    in
    ( same n 3, same "a" "b", same [ 1.5 ] [ 1.5 ] )


local : Int -> ( Bool, Bool )
local n =
    let
        { same, shown } =
            { same = \a b -> a == b, shown = \a -> Debug.toString a }

        twice x y =
            same x y && shown x == shown y
    in
    ( twice n 3, twice ( "a", 1.5 ) ( "a", 2.5 ) )


poly : a -> a -> ( Bool, String )
poly x y =
    let
        ( same, shown, _ ) =
            ( \a b -> a == b, \a -> Debug.toString [ a ], x )
    in
    ( same x y, shown y )


member : a -> List a -> Bool
member x xs =
    let
        ( has, rest ) =
            ( List.member, xs )

        go ys =
            has x ys
    in
    go rest


order : Int -> ( Order, Order, List String )
order n =
    let
        ( cmp, sorted ) =
            ( \a b -> compare a b, \l -> List.sort l )
    in
    ( cmp n 3, cmp "a" "b", sorted [ "b", "a" ] )


main =
    let
        _ =
            Debug.log "direct" (direct 3)

        _ =
            Debug.log "local" (local 3)

        _ =
            Debug.log "poly" ( poly 1 1, poly "a" "b", poly { x = 1.5, y = [ 'c' ] } { x = 1.5, y = [ 'c' ] } )

        _ =
            Debug.log "member" ( member 2 [ 1, 2 ], member "q" [ "a" ], member ( 1, 2.5 ) [ ( 1, 2.5 ) ] )

        _ =
            Debug.log "order" (order 3)
    in
    text "done"
