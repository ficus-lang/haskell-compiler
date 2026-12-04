module A exposing (f, g)


f x =
    g x


g : a -> b
g x =
    f x
