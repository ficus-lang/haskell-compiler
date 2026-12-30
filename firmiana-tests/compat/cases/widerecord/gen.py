"""COMPAT-FIX2: writes src/Main.elm: records of 255, 256 and 300 String fields in lists (Firmiana.Mono.Spill): fields, update, equality."""
def rec(n):
    f=["f%d"%i for i in range(n)]
    return ("type alias R%d =\n    { "%n+", ".join(x+" : String" for x in f)+" }\n\n\nmk%d s =\n    { "%n+", ".join('%s = s ++ "%d"'%(x,i) for i,x in enumerate(f))+" }\n\n\nsum%d : R%d -> Int\nsum%d r =\n    "%(n,n,n)+" + ".join("String.length r.%s"%x for x in f)+"\n")
s="module Main exposing (main)\n\nimport Html\n\n\n"
for n in (255,256,300): s+=rec(n)+"\n\n"
s+="lots s =\n    List.map mk300 [ s, s ++ \"x\" ]\n\n\nmain =\n    Html.text\n        (String.join \" \"\n            [ "
L=[]
for n in (255,256,300):
    L.append('String.fromInt (List.sum (List.map sum%d (List.map mk%d [ "a", "bc" ])))'%(n,n))
    L.append('String.join "," (List.map (\\r -> r.f%d) (List.map (\\r -> { r | f%d = "new" ++ r.f0 }) (List.map mk%d [ "p", "q" ])))'%(n-1,n-1,n))
    L.append('(if List.map mk%d [ "p", "q" ] == List.map mk%d [ "p", "q" ] then "eq" else "ne")'%(n,n))
    L.append('(if List.map mk%d [ "p", "q" ] == List.map (\\r -> { r | f%d = "z" }) (List.map mk%d [ "p", "q" ]) then "eq" else "ne")'%(n,n-1,n))
s+="\n            , ".join(L)+"\n            ]\n        )\n"
open("src/Main.elm", "w").write(s)
