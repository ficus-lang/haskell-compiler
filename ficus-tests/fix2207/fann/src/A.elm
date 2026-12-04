module A exposing (f, g)


f : a -> b
f x =
    g x


g x =
    f x
