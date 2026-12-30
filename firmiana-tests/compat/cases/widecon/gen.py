"""COMPAT-FIX2: writes src/Main.elm: constructors, closures and nested records with 255, 256 and 300 references (Firmiana.Mono.Spill):
match, rebuild, equality, a nested update, a constant, list reversal, a Dict."""
def con(n):
    v=["a%d"%i for i in range(n)]
    f=["f%d"%i for i in range(n)]
    return f'''type C{n}
    = C{n} {" ".join(["String"]*n)}
    | N{n}


con{n} s =
    C{n} {" ".join('(s ++ "%d")'%i for i in range(n))}


walk{n} c =
    case c of
        C{n} {" ".join(v)} ->
            String.join "" [ {", ".join(v)} ]

        N{n} ->
            ""


ends{n} c =
    case c of
        C{n} a0 {" ".join("_" for _ in range(n-3))} y z ->
            a0 ++ y ++ z

        N{n} ->
            "none"


swap{n} c =
    case c of
        C{n} {" ".join(v)} ->
            C{n} {" ".join(reversed(v))}

        N{n} ->
            N{n}


clo{n} s =
    let
''' + "\n\n".join(f'        a{i} =\n            s ++ "{i}"' for i in range(n)) + f'''
    in
    \\sep -> String.join sep [ {", ".join(v)} ]


type alias In{n} =
    {{ {", ".join(x+" : String" for x in f[:n//2])} }}


type alias Out{n} =
    {{ n : Int, a : In{n}, b : In{n}, last : String, x : Float }}


in{n} s =
    {{ {", ".join('%s = s ++ "%d"'%(x,i) for i,x in enumerate(f[:n//2]))} }}


out{n} s =
    {{ n = String.length s, a = in{n} s, b = in{n} (s ++ "b"), last = s ++ "last", x = 1.5 }}


fixed{n} =
    [ C{n} {" ".join('"k%d"'%i for i in range(n))}, N{n} ]


tests{n} =
    [ String.fromInt (List.sum (List.map (walk{n} >> String.length) (List.map con{n} words)))
    , String.join "," (List.map ends{n} (List.map swap{n} (List.map con{n} words)))
    , yes (List.map con{n} words == List.map con{n} words)
    , yes (List.map con{n} words == List.map (swap{n} >> swap{n}) (List.map con{n} words))
    , yes (List.map con{n} words == List.map swap{n} (List.map con{n} words))
    , String.fromInt (String.length (String.join "" (List.map (\\f -> f "-") (List.map clo{n} words))))
    , String.right 30 (String.join "" (List.concatMap (\\f -> [ f "-", f "+" ]) (List.map clo{n} words)))
    , yes (List.map out{n} words == List.map out{n} words)
    , yes (List.map out{n} words == List.map (nest{n} "z") (List.map out{n} words))
    , String.join "," (List.map (\\o -> o.last ++ o.a.f3 ++ o.b.f{n//2-1} ++ String.fromFloat o.x) (List.map (nest{n} "z") (List.map out{n} words)))
    , String.join "," (List.map ends{n} fixed{n})
    , yes (fixed{n} == List.map (swap{n} >> swap{n}) fixed{n})
    , String.join "," (List.map ends{n} (List.reverse (List.map con{n} words)))
    , keep{n} (List.map con{n} words)
    , dict{n}
    ]


nest{n} s o =
    let
        a =
            o.a
    in
    {{ o | a = {{ a | f3 = s }}, x = o.x + 1 }}


keep{n} l =
    String.join "," (List.map ends{n} (List.reverse l) ++ List.map ends{n} l)


dict{n} =
    let
        d =
            List.foldl (\\w -> Dict.insert w (out{n} w)) Dict.empty (words ++ words)
    in
    String.join "," (List.map .last (Dict.values (Dict.remove "p" d)) ++ List.map (.b >> .f1) (Dict.values d))
'''
s='''module Main exposing (main)

import Dict
import Html


words =
    [ "p", "qr", "s" ]


yes b =
    if b then
        "eq"

    else
        "ne"


'''
for n in (255,256,300): s+=con(n)+"\n\n"
s+='''main =
    Html.text (String.join " " (tests255 ++ tests256 ++ tests300))
'''
open("src/Main.elm", "w").write(s)
