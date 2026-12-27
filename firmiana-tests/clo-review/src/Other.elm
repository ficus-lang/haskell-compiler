module Other exposing (Same(..), go, use)


type Same a
    = Go Int a
    | No


go : Int -> Same String
go n =
    if n > 1 then No else Go (n * 7) "other"


use : (Int -> Same a) -> Int -> String
use f n =
    case f n of
        Go k _ -> "u" ++ String.fromInt k
        No -> "u"
