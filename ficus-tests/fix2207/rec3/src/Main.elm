module Main exposing (h, i, j)

import A


h : { v : Int, w : String } -> Bool
h =
    A.p


i : { v : Float, w : Char, z : () } -> Int
i =
    A.q


j : { v : (), w : () } -> String
j =
    A.r
