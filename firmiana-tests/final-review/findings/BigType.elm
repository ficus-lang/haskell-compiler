module BigType exposing (main)

-- REV-5, finding 3: `==` on a record type of 4000 parts or more (aliases are counted at every use) is refused: "grows without end"


type alias A =
    { a : Int, b : Int, c : Int, d : Int, e : Int, f : Int, g : Int, h : Int, i : Int, j : Int, k : Int, l : Int, m : Int, n : Int, o : Int, p : Int }


type alias B =
    { a : A, b : A, c : A, d : A, e : A, f : A, g : A, h : A, i : A, j : A, k : A, l : A, m : A, n : A, o : A, p : A }


type alias C =
    { a : B, b : B, c : B, d : B, e : B, f : B, g : B, h : B, i : B, j : B, k : B, l : B, m : B, n : B, o : B }


a : Int -> A
a n =
    { a = n, b = n, c = n, d = n, e = n, f = n, g = n, h = n, i = n, j = n, k = n, l = n, m = n, n = n, o = n, p = n }


b : Int -> B
b n =
    { a = a n, b = a n, c = a n, d = a n, e = a n, f = a n, g = a n, h = a n, i = a n, j = a n, k = a n, l = a n, m = a n, n = a n, o = a n, p = a n }


c : Int -> C
c n =
    { a = b n, b = b n, c = b n, d = b n, e = b n, f = b n, g = b n, h = b n, i = b n, j = b n, k = b n, l = b n, m = b n, n = b n, o = b n }


main : Program () () ()
main =
    Platform.worker { init = \_ -> let _ = Debug.log "same" (c 1 == c 2) in ( (), Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }
