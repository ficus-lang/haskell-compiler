module Probe exposing (..)

import Helper exposing (..)
import Helper as H


{-| Make a pair.

    {- an example -}
    pair 1 2

-}
pair : a -> b -> ( a, b )
pair x y =
    ( x, y )


keep : a -> Int
keep x =
    let
        g y =
            ( y, x )
    in
    String.length (Tuple.first (g "s"))


plain n =
    n + 1


fields { y -- x is next
       , x } =
    x + y


uni { naïve, na } =
    naïve ++ na


ident : Int
ident =
    let
        same v =
            v
    in
    same 1 + String.length (same "s")


useId : Id
useId =
    Id "a"


color : Color
color =
    Green


qualified : Int
qualified =
    H.helper (helper 1)


emoji : String -> String
emoji word =
    "😀😀" ++ word ++ "😀" ++ word


bump : { r | count : Int } -> { r | count : Int }
bump rec =
    { rec | count = rec.count + 1 }
