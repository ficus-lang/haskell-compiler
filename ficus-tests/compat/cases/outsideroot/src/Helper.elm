module Helper exposing (msg)


msg : Int -> String
msg n =
    "helper " ++ String.fromInt (n * 2)
