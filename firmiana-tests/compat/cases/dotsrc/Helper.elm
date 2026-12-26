module Helper exposing (sum)


sum : List Int -> Int
sum =
    List.foldl (+) 0
