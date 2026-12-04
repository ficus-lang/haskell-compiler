module A exposing (isEven, isOdd, pairUp)


isEven n =
    if n == 0 then
        True

    else
        isOdd (n - 1)


isOdd n =
    if n == 0 then
        False

    else
        isEven (n - 1)


pairUp xs =
    case xs of
        [] ->
            []

        x :: rest ->
            ( x, isEven (List.length rest) ) :: pairDown rest


pairDown ys =
    case ys of
        [] ->
            []

        y :: rest ->
            ( y, isOdd (List.length rest) ) :: pairUp rest
