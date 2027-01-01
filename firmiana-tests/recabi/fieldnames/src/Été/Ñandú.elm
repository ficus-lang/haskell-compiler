module Été.Ñandú exposing (Größe(..), größe)


type Größe
    = Klein Int
    | Groß


größe : Größe -> Int
größe g =
    case g of
        Klein n ->
            n

        Groß ->
            100
