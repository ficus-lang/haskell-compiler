module Captured exposing (main)

-- FIX-PVSCOPE: the update of every field of a captured record (`rD`) is the only use of it in the function. The evaluation of `rD` for
-- nothing went, so the function captured it no more, but the counts were inserted for the captures of before. Reduced from
-- titan/elm-naive-ui (Table.rowDefaults in Sections.Data). Expected (expected/captured.out): elm0193 on this file.

import Platform


type alias Row =
    { name : String, cells : List String }


row : Int -> Row
row n =
    { name = String.fromInt n, cells = [ String.fromInt (n + 1) ] }


show : List Row -> String
show rows =
    String.join ";" (List.map (\r -> r.name ++ ":" ++ String.join "," r.cells) rows)


{-| a second captured record stays -}
one : Int -> String
one n =
    let
        rD =
            row n

        cD =
            row (n + 5)

        oneRow ( name, taste ) =
            { rD | name = name, cells = taste :: cD.cells }
    in
    show ({ rD | cells = [] } :: List.map oneRow [ ( "Yuzu", "sharp" ), ( "Mango", "sweet" ) ])


{-| captured by two functions -}
two : Int -> String
two n =
    let
        rD =
            row n

        cD =
            row (n + 5)

        twoFruit ( name, taste ) =
            { rD | name = name, cells = taste :: cD.cells }

        twoNut name =
            { rD | name = name, cells = cD.name :: cD.cells }
    in
    show ({ rD | cells = [] } :: List.map twoFruit [ ( "Yuzu", "sharp" ) ] ++ List.map twoNut [ "Hazel", "Pecan" ])


{-| captured by a function in a function -}
inner : Int -> String
inner n =
    let
        rD =
            row n

        cD =
            row (n + 5)

        group ( name, tastes ) =
            List.map (\taste -> { rD | name = name, cells = taste :: cD.cells }) tastes
    in
    show ({ rD | cells = [] } :: List.concatMap group [ ( "Yuzu", [ "sharp", "sour" ] ), ( "Mango", [ "sweet" ] ) ])


{-| nothing else is captured: the closure would be a static one -}
only : Int -> String
only n =
    let
        rD =
            row n

        onlyRow ( name, taste ) =
            { rD | name = name, cells = [ name, taste ] }
    in
    show ({ rD | cells = [] } :: List.map onlyRow [ ( "Yuzu", "sharp" ), ( "Mango", "sweet" ) ])


{-| the record has no references: the count checker had nothing to say, and the C did not compile (the function and its twin differed) -}
numbers : Int -> String
numbers n =
    let
        rD =
            { a = n, b = n + 1 }

        cD =
            List.map String.fromInt [ n, n + 1 ]

        numbersRow ( name, taste ) =
            let
                p =
                    { rD | a = String.length name, b = 2 }
            in
            { name = String.fromInt (p.a + p.b), cells = taste :: cD }
    in
    show (row rD.a :: List.map numbersRow [ ( "Yuzu", "sharp" ), ( "Mango", "sweet" ) ])


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\f _ -> always () (Debug.log "captured" (f 3))) () [ one, two, inner, only, numbers ], Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
