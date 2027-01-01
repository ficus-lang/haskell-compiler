module FieldOthers exposing (main)

-- FIX-FIELDS: the other names that may hold any letter: functions, variables, parameters, types, constructors, type variables, modules. In C
-- they become ASCII (Firmiana.Mono.CGen.CName): letters above U+FFFF and ꙋ are not allowed in C99 names, and two names of one function may not
-- give the same C name.

import Été.Ñandú as É exposing (Größe(..))


type Ärger ä
    = Ö ä
    | Ø { ä : ä, 𐐨 : Int }
    | 𐐀x


wert : Ärger Int -> Int
wert ärger =
    case ärger of
        Ö 𝑥 ->
            𝑥

        Ø { ä, 𐐨 } ->
            ä * 10 + 𐐨

        𐐀x ->
            0


summe : Int -> Int -> Int -> Int -> Int -> Int -> Int
summe a中 a_4e2d_ a_4e2d ꙋ u_a_4e2d_ a_中 =
    a中 + 10 * a_4e2d_ + 100 * a_4e2d + 1000 * ꙋ + 10000 * u_a_4e2d_ + 100000 * a_中


zähle : Int -> Int -> Int -> Int
zähle 𐐩 xᵃ nⁿ =
    if 𐐩 <= 0 then
        xᵃ * 10 + nⁿ

    else
        zähle (𐐩 - 1) nⁿ (xᵃ + 𐐩)


größer : Int -> (Int -> Int)
größer 𝑦 =
    let
        𝑧 =
            𝑦 * 2

        innen ℓ =
            ℓ + 𝑧 + 𝑦
    in
    innen


show : String -> a -> ()
show label x =
    let
        _ =
            Debug.log label x
    in
    ()


checks : Int -> List ()
checks n =
    [ show "wert" (List.map wert [ Ö n, Ø { ä = n, 𐐨 = 2 }, 𐐀x ])
    , show "constructors" [ Ö n, Ø { ä = n, 𐐨 = 2 }, 𐐀x ]
    , show "summe" (summe n 2 3 4 5 6)
    , show "zähle" (zähle 9 n 2)
    , show "größer" (List.map (größer n) [ 1, 2 ])
    , show "module" ( É.größe (Klein n), É.größe Groß, Groß )
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (checks (List.length [ () ])), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
