"""gen.py -- random programs for run.py: loops over ranges (type, direction, step, offsets) that read and write one or two vectors of counted and
uncounted elements, with early exits, filters, shared and unique vectors; every loop runs on ranges at and over the edges of its vectors."""
import random

IMPORTS = ["Int8", "Word8", "Word32", "Word64"]
ELEMS = {   # type: (first vector's element at i, default, printable)
    "Int": ("i * 7 + 1", "1000", "x"),
    "String": ("\"e\" ++ String.fromInt i", "\"?\"", "x"),
    "( Int, String )": ("( i, \"p\" ++ String.fromInt i )", "( -1, \"?\" )", "x"),
    "(Vector Int)": ("Vector.initialize (i + 1) (\\q -> q + i)", "Vector.empty", "Vector.toList x"),
    "Word8": ("Word8.fromInt (i * 50)", "(Word8.fromInt 9)", "x"),
    "(Int -> Int)": ("(\\q -> q * 2 + i)", "identity", "x 5"),
    "{ a : Int, s : List Int }": ("{ a = i, s = [ i, i + 1 ] }", "{ a = -1, s = [] }", "x"),
    "(Maybe String)": ("(if modBy 2 i == 0 then Nothing else Just (String.fromInt i))", "Nothing", "x"),
}


class G:
    def __init__(self, seed): self.r = random.Random(seed); self.small = seed % 2 == 1      # odd seeds: bodies below the pass's limit of 80 nodes

    def ch(self, *xs): return self.r.choice(xs)

    def idx(self, ix):
        c = self.ch(0, 0, 0, 1, -1, 2, -2, 3)
        return self.ch("(%s + %d)" % (ix, c), "(%d + %s)" % (c, ix), "(%s - %d)" % (ix, -c)) if c else ix

    def wild(self, ix):      # an index that is not the element plus a literal, or no index at all
        return self.ch("(%s * 2)" % ix, "(5 - %s)" % ix, "extra", "(%s // 2)" % ix)

    def get(self, t, ix, v):
        i = self.idx(ix) if self.r.random() < 0.85 else self.wild(ix)
        d = ELEMS[t][1]
        return self.ch("Maybe.withDefault %s (Vector.get %s %s)" % (d, i, v), "(case Vector.get %s %s of\n Just found ->\n found\n\n Nothing ->\n %s)" % (i, v, d) if False else "at%s %s %s" % (TAG[t], i, v))

    def num(self, t, e):     # an Int from an element
        return {"Int": "%s", "String": "String.length (%s)", "( Int, String )": "Tuple.first (%s)", "(Vector Int)": "Vector.length (%s)", "Word8": "Word8.toInt (%s)",
                "(Int -> Int)": "(%s) 3", "{ a : Int, s : List Int }": "(%s).a", "(Maybe String)": "String.length (Maybe.withDefault \"\" (%s))"}[t] % e

    def val(self, t, ix, vs):    # a new element; vs: the vectors in reach ((name, type))
        same = [v for v, u in vs if u == t]
        a = self.get(t, ix, self.r.choice(same)) if same and self.r.random() < 0.85 else ELEMS[t][0].replace("i", "extra") if t in ("Int",) else ELEMS[t][1]
        v, u = self.r.choice(vs)
        n = self.ch(ix, "extra") if self.small else self.ch(ix, "extra", "(%s)" % self.num(u, self.get(u, ix, v)), "Vector.length " + v)
        return {"Int": "modBy 10007 (%s * 3 + %s)" % ("(%s)" % a, n), "String": "String.left 9 (%s ++ String.fromInt (%s))" % ("(%s)" % a, n),
                "( Int, String )": "Tuple.mapFirst (\\q -> modBy 999 (q + %s)) (%s)" % (n, a), "(Vector Int)": "Vector.set 0 (%s) (%s)" % (n, a),
                "Word8": "Word8.fromInt (%s + Word8.toInt (%s))" % (n, a), "(Int -> Int)": "compose%s (%s) (%s)" % (self.ch("A", "B"), a, n),
                "{ a : Int, s : List Int }": "addTo (%s) (%s)" % (n, a), "(Maybe String)": "Maybe.map (\\q -> String.left 5 (q ++ String.fromInt (%s))) (%s)" % (n, a)}[t]

    def upd(self, t, ix, w, vs, depth=0):
        i = self.idx(ix) if self.r.random() < 0.9 else self.wild(ix)
        inner = w if depth > 1 or self.small or self.r.random() < 0.65 else "(%s)" % self.upd(t, ix, w, vs, depth + 1)
        k = self.r.random()
        if k < 0.5: return "Vector.set %s (%s) %s" % (i, self.val(t, ix, vs), inner)
        if k < 0.7: return "Vector.swap %s %s %s" % (i, self.idx(ix), inner)
        if k < 0.85 and t in ("Int", "Word8", "( Int, String )"):
            return "Vector.update %s (\\old -> %s) %s" % (i, {"Int": "modBy 10007 (old * 5 + 1)", "Word8": "Word8.fromInt (Word8.toInt old + 77)", "( Int, String )": "( Tuple.first old + 1, Tuple.second old )"}[t], inner)
        if k < 0.9: return "Vector.push (%s) %s" % (self.val(t, ix, vs), inner) if self.r.random() < 0.2 else inner
        return "(if modBy 3 %s == %d then %s else %s)" % (ix, self.ch(0, 1, 2), "Vector.set %s (%s) %s" % (i, self.val(t, ix, vs), w), inner)

    def func(self, n):
        ty = self.ch("Int", "Int", "Int", "Int", *IMPORTS)
        signed = ty in ("Int", "Int8")
        st = self.ch(1, 1, 1, 2, 3, 5) * (self.ch(1, 1, -1) if signed else 1)
        if self.r.random() < 0.06: st = 2 ** 62 if ty == "Int" else 100
        lit = str(st) if ty == "Int" else "%s.fromInt %d" % (ty, st)
        rng = "lo .. hi" if st == 1 else "lo .. %s .. hi" % lit
        ix0 = "i" if ty == "Int" else "%s.toInt i" % ty
        t, u = self.r.choice(list(ELEMS)), self.r.choice(list(ELEMS))
        if self.r.random() < 0.4: u = t
        pre, ix = "", "(%s)" % ix0 if ty != "Int" else "i"
        if self.r.random() < 0.35:
            pre = "let\n            j =\n                %s + %d\n        in\n        " % (ix, self.ch(0, 1, -1)); ix = "j"
        if self.r.random() < 0.15: rng += " |> Iter.filter (\\i -> modBy 3 %s /= 1)" % ("(%s)" % ix0)
        if self.r.random() < 0.08 and ty == "Int": rng += " |> Iter.map (\\i -> i + 1)"
        if self.r.random() < 0.08: rng += " |> Iter.take 3"
        shape = self.ch("read", "write", "write", "write", "while", "find", "pair")
        sig = "f%d : Int -> %s -> %s -> Vector (%s) -> Vector (%s) -> " % (n, ty, ty, t, u)
        head = "f%d extra lo hi v0 v1 =\n    %s" % (n, rng)
        pw = lambda acc: "(\\x -> %s) |> Iter.foldl" % ELEMS[t][2]
        vs = [("v1", u)]
        if shape == "read":
            e = " + ".join("(%s)" % self.num(q, self.get(q, ix, v)) for v, q in [("v0", t), ("v1", u)][: self.ch(1, 2)])
            return sig + "Int\n" + head + "\n    |> Iter.foldl (\\i s ->\n        %smodBy 100003 (s * 31 + %s)) 0\n" % (pre, e), ty, st, t, u, "n"
        if shape == "find":
            return sig + "Int\n" + head + "\n    |> Iter.find (\\i ->\n        %s%s > extra * 5) |> Maybe.map (\\i -> %s) |> Maybe.withDefault -77\n" % (pre, "(%s)" % self.num(t, self.get(t, ix, "v0")), ix0), ty, st, t, u, "n"
        if shape == "pair":
            return sig + "( Int, Vector (%s) )\n" % t + head + "\n    |> Iter.foldl (\\i ( s, w ) ->\n        %s( modBy 100003 (s * 7 + %s), %s )) ( 0, v0 )\n" % (pre, "(%s)" % self.num(t, self.get(t, ix, "w")), self.upd(t, ix, "w", vs + [("w", t)])), ty, st, t, u, "p"
        own = vs + [("w", t)] + ([("v0", t)] if self.r.random() < 0.4 else [])
        if shape == "while":
            return sig + "Vector (%s)\n" % t + head + "\n    |> Iter.foldlWhile (\\i w ->\n        %sif %s > extra * 9 then\n            Step.Done (%s)\n\n        else\n            Step.Loop (%s)) v0\n" % (
                pre, "(%s)" % self.num(t, self.get(t, ix, "w")), self.ch("w", self.upd(t, ix, "w", own)), self.upd(t, ix, "w", own)), ty, st, t, u, "v"
        return sig + "Vector (%s)\n" % t + head + "\n    |> Iter.foldl (\\i w ->\n        %s%s) v0\n" % (pre, self.upd(t, ix, "w", own)), ty, st, t, u, "v"


TAG = {t: str(k) for k, t in enumerate(ELEMS)}


def program(seed, loops=7):
    g = G(seed)
    out, shows = [], []
    for n in range(loops):
        text, ty, st, t, u, kind = g.func(n)
        out.append(text)
        pr = lambda t, v: "(List.map (\\x -> %s) (Vector.toList %s))" % (ELEMS[t][2], v)
        res = {"n": lambda e: e, "v": lambda e: "(%s)" % pr(t, "(%s)" % e), "p": lambda e: "(Tuple.mapSecond (\\w -> %s) (%s))" % (pr(t, "w"), e)}[kind]
        for _ in range(9):
            la, lb = g.r.choice([0, 1, 2, 3, 5, 8, 13]), g.r.choice([0, 3, 8, 13])
            if g.r.random() < 0.6: lb = la
            m = min(la, lb) if g.r.random() < 0.7 else max(la, lb)
            a, b = g.r.choice([0, 0, 1, 2, 3, -1]), m - 1 - g.r.choice([0, 0, 1, 2, 3, -1])
            if g.r.random() < 0.1: a, b = b, a
            if st < 0: a, b = b, a
            if ty != "Int":
                if not ty.startswith("Int"): a, b = max(a, 0), max(b, 0)
                if g.r.random() < 0.12 and ty in ("Int8", "Word8"): b = 127 if ty == "Int8" else 255
                a, b = "(%s.fromInt %d)" % (ty, a), "(%s.fromInt %d)" % (ty, b)
            elif g.r.random() < 0.3 and st > 5: b = 9223372036854775807
            v0, v1 = "(mk%s %d)" % (TAG[t], la), "(mk%s %d)" % (TAG[u], lb)
            ex = g.r.choice([0, 1, 2, 5, 100, 100])
            call = "f%d %d %s %s" % (n, ex, a, b)
            way = g.r.random()
            if way < 0.4: e = res("%s %s %s" % (call, v0, v1))                      # both unique
            elif way < 0.7 or t != u:                                           # v0 is held by others
                e = "(\\v -> ( %s, %s )) %s" % (res("%s v %s" % (call, v1)), pr(t, "v"), v0)
            else: e = "(\\v -> ( %s, %s )) %s" % (res("%s v v" % call), pr(t, "v"), v0)     # one vector twice
            shows.append("show \"f%d %s\" (%s)" % (n, (str(a) + " " + str(b)).replace("(", "").replace(")", "") + " %d %d" % (la, lb), e))
    src = "module Main exposing (main)\n\n" + "".join("import %s exposing (%s)\n" % (t, t) for t in sorted(IMPORTS)) + "import Iter\nimport Step\nimport Vector exposing (Vector)\n\n\n"
    for t, (first, default, _) in ELEMS.items():
        src += "mk%s : Int -> Vector (%s)\nmk%s n =\n    Vector.initialize n (\\i -> %s)\n\n\n" % (TAG[t], t, TAG[t], first)
        src += "at%s : Int -> Vector (%s) -> %s\nat%s k v =\n    let\n        j =\n            k + 0\n    in\n    case Vector.get j v of\n        Just found ->\n            found\n\n        Nothing ->\n            %s\n\n\n" % (TAG[t], t, t, TAG[t], default)
    src += "composeA : (Int -> Int) -> Int -> (Int -> Int)\ncomposeA f n =\n    \\q -> modBy 1009 (q + n)\n\n\ncomposeB : (Int -> Int) -> Int -> (Int -> Int)\ncomposeB f n =\n    \\q -> modBy 1009 (f (q + n))\n\n\n"
    src += "addTo : Int -> { a : Int, s : List Int } -> { a : Int, s : List Int }\naddTo n r =\n    { r | a = modBy 1009 (r.a + n), s = List.take 4 (n :: r.s) }\n\n\n"
    src += "\n\n".join(out) + "\n\nreport : () -> List ()\nreport _ =\n    [ " + "\n    , ".join(shows) + "\n    ]\n\n\n"
    import run
    return src + run.MAIN % "(report ())"


if __name__ == "__main__":
    import sys; print(program(int(sys.argv[1])))
