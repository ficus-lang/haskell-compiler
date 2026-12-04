module A exposing (f, g)


f : a -> b
f x =
    g x


g : a -> b
g x =
    f x
