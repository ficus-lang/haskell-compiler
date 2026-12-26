module A exposing (f, g)


f n =
    g (n - 1)


g n =
    f n
