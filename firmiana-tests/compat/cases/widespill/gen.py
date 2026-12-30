"""COMPAT-FIX2: writes src/Main.elm: more than one spill cell (Firmiana.Mono.Spill): a record of 600 fields, a constructor with two of
them, a partial application of 296 arguments."""
n=600; f=["f%d"%i for i in range(n)]; m=300; v=["a%d"%i for i in range(m)]
s='''module Main exposing (main)

import Html


type C
    = C %s


type Pair
    = Pair Big Int Big


type alias Big =
    { %s }


big s =
    { %s }


walk (C %s) =
    String.concat [ %s ]


part s =
    C %s


end g =
    g %s


swap (Pair a n b) =
    Pair b (n + 1) { a | f599 = "u" }


show (Pair a n b) =
    a.f0 ++ a.f599 ++ String.fromInt n ++ b.f0 ++ b.f300 ++ b.f599


main =
    Html.text
        (String.join " "
            (List.map (big >> (\\r -> r.f0 ++ r.f254 ++ r.f255 ++ r.f510 ++ r.f598 ++ r.f599)) [ "p", "q" ]
                ++ List.map (part >> end >> walk) [ "a", "b" ]
                ++ List.concatMap (\\p -> List.map (\\g -> walk (end g)) [ p, p ]) (List.map part [ "x", "y" ])
                ++ List.map show (List.map (swap >> swap >> swap) (List.map (\\s -> Pair (big s) 1 (big (s ++ "-"))) [ "l", "m" ]))
            )
        )
'''%(" ".join(["String"]*m), ", ".join(x+" : String" for x in f), ", ".join('%s = s ++ "%d"'%(x,i) for i,x in enumerate(f)), " ".join(v), ", ".join(v), " ".join('(s ++ "%d")'%i for i in range(m-4)), " ".join('"e%d"'%i for i in range(4)))
open("src/Main.elm", "w").write(s)
