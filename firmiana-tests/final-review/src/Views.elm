module Views exposing (main)

-- COMPAT-FIX2 5 (Rc.Base.neededAfter): a view of a view of a matched value beside a use of its deferred variable, in every place that is
-- evaluated in an order of its own: arguments, constructors, records, tuples, lists, conditions, scrutinees, function values

import Array exposing (Array)


type T
    = No Int
    | Yes (Array (List Int)) String


type P
    = P (List Int) (Array (List Int)) T


get i a =
    Maybe.withDefault [] (Array.get i a)


call i t =
    case t of
        No _ ->
            t

        Yes a s ->
            if s == "no" then
                t

            else
                build (get i a) a (s ++ "c")


build xs a s =
    Yes (Array.push (0 :: xs) a) s


con i t =
    case t of
        No n ->
            P [] Array.empty t

        Yes a s ->
            if String.length s > 9 then
                P [ 1 ] a t

            else
                P (get i a) (Array.set i [ 7 ] a) (No 1)


tup i t =
    case t of
        No _ ->
            ( [], t )

        Yes a s ->
            case Array.get i a of
                Nothing ->
                    ( [ 1 ], t )

                Just xs ->
                    ( List.reverse xs, Yes (Array.set i (i :: xs) a) s )


both i t =
    case t of
        No _ ->
            t

        Yes a s ->
            if List.length (get i a) > 1 && List.length (get (i + 1) a) > 0 || s == "z" then
                Yes (Array.push (get i a) a) s

            else if get i a == [] then
                t

            else
                Yes (Array.slice 0 2 a) (s ++ String.fromInt (List.length (get i a)))


chain i f t =
    case t of
        No _ ->
            f t

        Yes a s ->
            let
                xs =
                    get i a

                n =
                    List.length xs

                b =
                    if n > 1 then
                        Array.set i (n :: xs) a

                    else
                        a
            in
            case get 0 b of
                [] ->
                    f t

                y :: ys ->
                    f (Yes (Array.set 0 ys b) (s ++ String.fromInt y))


twice i t =
    case t of
        No _ ->
            [ t ]

        Yes a s ->
            [ Yes (Array.set i [] a) s, Yes (Array.set i (get i a) a) (s ++ "k"), if i > 1 then t else No 3 ]


lam i t =
    case t of
        No _ ->
            \_ -> t

        Yes a s ->
            case Array.get i a of
                Nothing ->
                    \_ -> t

                Just xs ->
                    \k -> Yes (Array.set i (k :: xs) a) s


showT t =
    case t of
        No n ->
            "No" ++ String.fromInt n

        Yes a s ->
            "Yes" ++ String.join ";" (List.map (List.map String.fromInt >> String.join ",") (Array.toList a)) ++ s


showP (P xs a t) =
    String.join "," (List.map String.fromInt xs) ++ "|" ++ showT (Yes a "") ++ "|" ++ showT t


mk k s =
    if k == 0 then
        No 0

    else
        Yes (Array.initialize k (\i -> List.range i (i + 2 - modBy 2 i))) s


main : Program () () ()
main =
    let
        run i k s =
            let
                keep =
                    mk k s

                line t =
                    [ showT (call i t), showP (con i t), (\( xs, u ) -> String.fromInt (List.sum xs) ++ showT u) (tup i t), showT (both i t), showT (chain i identity t), String.join "&" (List.map showT (twice i t)), showT (lam i t 5), showT (lam i t 6) ]

                once =
                    [ showT (call i (mk k s)), showP (con i (mk k s)), (\( xs, u ) -> String.fromInt (List.sum xs) ++ showT u) (tup i (mk k s)), showT (both i (mk k s)), showT (chain i identity (mk k s)), String.join "&" (List.map showT (twice i (mk k s))), showT (lam i (mk k s) 5) ]
            in
            Debug.log "l" (line keep ++ once ++ [ showT keep ])

        _ =
            List.concatMap (\i -> List.concatMap (\k -> List.concatMap (\s -> run i k s) [ "", "no", "z", "abcdefghijk" ]) [ 0, 1, 3, 40 ]) [ 0, 1, 2, -1, 33 ]
    in
    Platform.worker { init = \_ -> ( (), Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }
