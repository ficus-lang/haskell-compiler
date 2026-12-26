module A exposing (isEven, isOdd, pairUp)


isEven : number -> Bool
isEven n =
    if n == 0 then
        True

    else
        isOdd (n - 1)


isOdd : number -> Bool
isOdd n =
    if n == 0 then
        False

    else
        isEven (n - 1)


pairUp : List a -> List ( a, Bool )
pairUp xs =
    case xs of
        [] ->
            []

        x :: rest ->
            ( x, isEven (List.length rest) ) :: pairDown rest


pairDown : List a -> List ( a, Bool )
pairDown ys =
    case ys of
        [] ->
            []

        y :: rest ->
            ( y, isOdd (List.length rest) ) :: pairUp rest
