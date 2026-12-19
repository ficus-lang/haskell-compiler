module Helper exposing (..)


type Id
    = Id String


{-| The colors. -}
type Color
    = Red
    | Green


helper : Int -> Int
helper n =
    n + 1
