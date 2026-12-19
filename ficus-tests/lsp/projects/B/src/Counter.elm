module Counter exposing (describe, step)


step : Int -> Int -> Int
step delta count =
    count + delta


describe count =
    "Count: " ++ String.fromInt count
