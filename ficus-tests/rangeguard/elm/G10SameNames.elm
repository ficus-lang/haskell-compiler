module Main exposing (main)

-- the Elm text of ../cases/G10SameNames.fic (List.range and Array in place of the range and Vector); gives ../expected/G10SameNames.out

import Array exposing (Array)


type Shape
    = Dot
    | Circle { size : Int, name : String }
    | Square { corner : Bool, side : Int, weight : Int }


type Two
    = Two Int Int
    | One Int


show : String -> a -> ()
show name value =
    always () (Debug.log name value)


all : List () -> ()
all _ =
    ()


vec : Int -> Array Int
vec n =
    Array.initialize n (\i -> i * 7 + 1)


at : Int -> Array Int -> Int
at i v =
    Maybe.withDefault -5 (Array.get i v)


{-| two records of different types, both `r`, next to each other
-}
sibling : Int -> Int -> Array Int -> Int
sibling lo hi v =
    List.range lo hi
        |> List.foldl
            (\i s ->
                (case Circle { size = at i v + s, name = "c" } of
                    Circle r ->
                        r.size * 3

                    Square r ->
                        r.side

                    Dot ->
                        0
                )
                    + (case Square { corner = i > 2, side = i + at (i + 1) v, weight = s } of
                        Circle r ->
                            r.size

                        Square r ->
                            if r.corner then
                                r.side - r.weight

                            else
                                r.side + r.weight

                        Dot ->
                            1
                      )
            )
            0


{-| the same beside a parameter `r` that the loop reads after both
-}
param : Int -> Int -> Int -> Array Int -> Int
param r lo hi v =
    List.range lo hi
        |> List.foldl
            (\i s ->
                (case Circle { size = at i v, name = "p" } of
                    Circle q ->
                        q.size + r

                    Square q ->
                        q.side

                    Dot ->
                        0
                )
                    * (case Square { corner = s > 9, side = at i v - r, weight = r } of
                        Circle q ->
                            q.size

                        Square q ->
                            q.side + q.weight * 2 + r

                        Dot ->
                            1
                      )
                    + s
                    - r
            )
            r


{-| a name that the scrutinee and the branch both bind: the silent form (`int64_t v_r = v_r;`)
-}
inner : Int -> Int -> Array Int -> Int
inner lo hi v =
    List.range lo hi
        |> List.foldl
            (\i s ->
                case Two (at i v) s of
                    Two r t ->
                        (case
                            Two
                                (case Two t 2 of
                                    Two r2 u ->
                                        r2 * u + r

                                    One r2 ->
                                        r2
                                )
                                r
                         of
                            Two t2 r3 ->
                                t2 - r3 * 2 + t

                            One t2 ->
                                t2
                        )
                            + r

                    One r ->
                        r
            )
            1


{-| a loop that writes
-}
write : Int -> Int -> Array Int -> Array Int
write lo hi v =
    List.range lo hi
        |> List.foldl
            (\i w ->
                Array.set i
                    ((case Circle { size = at i w, name = "w" } of
                        Circle r ->
                            r.size + i

                        Square r ->
                            r.side

                        Dot ->
                            0
                     )
                        + (case Square { corner = i == 0, side = at i w, weight = i } of
                            Circle r ->
                                r.size

                            Square r ->
                                r.side * 10 + r.weight

                            Dot ->
                                1
                          )
                    )
                    w
            )
            v


report : () -> ()
report _ =
    all
        [ show "sibling" [ sibling 0 4 (vec 6), sibling 0 5 (vec 6), sibling -1 4 (vec 6), sibling 3 2 (vec 6) ]
        , show "param" [ param 3 0 5 (vec 6), param 3 0 6 (vec 6), param -2 2 4 (vec 6), param 1 -3 4 (vec 6) ]
        , show "inner" [ inner 0 5 (vec 6), inner 0 6 (vec 6), inner -1 5 (vec 6), inner 5 5 (vec 6) ]
        , show "write" (List.map Array.toList [ write 0 5 (vec 6), write 0 9 (vec 6), write -1 3 (vec 6), write 2 2 (vec 3) ])
        ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( report (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
