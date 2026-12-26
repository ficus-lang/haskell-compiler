module A exposing (f, g)


f x =
    g x []


g x y =
    f x
