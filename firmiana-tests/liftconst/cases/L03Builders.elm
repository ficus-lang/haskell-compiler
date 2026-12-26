module Main exposing (main)

-- Builders written by the user: non-recursive functions whose bodies are total and cheap (case, if, let, records, the allowed kernels),
-- builders calling builders, builders that read top level values (the lifted value comes after them), and a partial application
-- (a closure that captures a let variable: not closed, stays); partial applications of a known function (closures; the body does not
-- run) are lifted.
-- LIFT author/project:Main.useShapes
-- LIFT author/project:Main.useLabels
-- LIFT author/project:Main.useTable
-- NOLIFT author/project:Main.usePartial
-- LIFT author/project:Main.usePap


type Shape
    = Circle Float
    | Rect { w : Float, h : Float }
    | Group String (List Shape)


circle : Float -> Shape
circle r =
    if r < 0 then
        Circle 0

    else
        Circle r


square : Float -> Shape
square s =
    Rect { w = s, h = s }


group : String -> List Shape -> Shape
group name shapes =
    case shapes of
        [] ->
            Group (name ++ "(empty)") []

        _ ->
            Group name shapes


label : String -> Int -> { text : String, code : Int, upper : Bool }
label s n =
    { text = String.append "L-" s, code = Char.toCode 'a' + n * 2, upper = s == "" || n > 3 }


table : Int -> List ( Int, String )
table k =
    [ ( k, unit ), ( k + 1, unit ++ unit ) ]


unit : String
unit =
    "u" ++ suffix


suffix : String
suffix =
    "!"


pair : Int -> Int -> ( Int, Int )
pair a b =
    ( a, b )


useShapes : Int -> List Shape
useShapes k =
    [ group "g" [ circle 1.5, square 2, circle -1 ], group "e" [], circle (toFloat k) ]


useLabels : Int -> List { text : String, code : Int, upper : Bool }
useLabels k =
    if k > 0 then
        [ label "x" 1, label "" 5 ]

    else
        []


useTable : Int -> List ( Int, String )
useTable k =
    table 3 ++ table k


usePartial : List Int -> List ( Int, Int )
usePartial xs =
    List.map (pair 7) xs


apply2 : (Int -> Int -> Int) -> List (Int -> Int)
apply2 f =
    [ f 1, f 2 ]


usePap : Int -> List Int
usePap k =
    List.map (\g -> g k) (apply2 (\a b -> a * 10 + b))


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "shapes" (useShapes 3)

                    _ =
                        Debug.log "labels" (useLabels 1)

                    _ =
                        Debug.log "table" (useTable 9)

                    _ =
                        Debug.log "partial" (usePartial [ 1, 2 ])

                    _ =
                        Debug.log "pap" ( usePap 3, usePap 4 )
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
