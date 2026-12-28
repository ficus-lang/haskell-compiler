#!/usr/bin/env python3
"""REV-4 (docs/notes/STR-4-REVIEW.md): random programs for STR-4, the strings that grow in place.

  python3 firmiana-tests/str4-review/fuzz.py --elm B --elm-ref bin/elm0193 --elm-home H --seeds 1-200 [--minutes 10] [--fault NAME] [--keep DIR] [-j 2]

Each seed is one module of step functions, loops and folds over Strings, tuples, triples, records and lists of Strings, with `++`, String.concat
and String.join on operands that die, that are kept, that are views of each other, that stand in two places, and that go through functions
used as values. Every function is called with values that nothing else holds, with values that are printed again afterwards, with one value in
two arguments, and with a text and a view of it.
The references: Elm 0.19.3 under node, and the C with FIRMIANA_NO_STRGROW=1. The C with STR-4 must print the same: TinyC with the pool,
clang -O0 with ASan + UBSan (no pool, leaks), TinyC with FMN_DROP_ALL; every fourth seed also the C of FIRMIANA_NO_STRGROW_PARAMS=1 and
_PARTS=1, clang -O2 and WASM (with WASI_SDK_PATH); always 0 objects live.
--fault NAME plants one fault of FAULTS in the C with STR-4 (the runtime, or the calls that the compiler wrote): the run must then FAIL; the
last line counts the seeds that found it. Run it inside one memory-limited scope.
Last line: `str4-fuzz: N ok, M failures, K skipped (...)`."""
import argparse, concurrent.futures as cf, os, random, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
CC = ["-std=gnu99", "-w", "-ffp-contract=off", "-DFMN_STATS"]
SAN = ["-O0", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL"]

# name: (old text, new text, which occurrence or None for the only one). "call:" faults change the K-th call that the compiler wrote.
FAULTS = {
    "owner": ("return fmn_is_unique(s);", "return 1;"),
    "cache": ("if (s == fmn_us_cs && FMN_SV_OWNERS(s) == 2) fmn_us_release();", "if (s == fmn_us_cs && FMN_SV_OWNERS(s) == 2) return 1;"),
    "viewparent": (" || !fmn_sg_unique(p)) goto fresh;", ") goto fresh;"),
    "shell": ("fmn_free_shell(s); s = p;", "s = p;"),
    "fits": ("#define FMN_SG_FITS(a, n) (fmn_is_unique(a) && ", "#define FMN_SG_FITS(a, n) ("),
    "slide": ("memmove(d, FMN_STR(s)->data, (size_t)n + 1); FMN_STR(s)->data = d;", "memmove(d, FMN_STR(s)->data, (size_t)n + 1);"),
    "room": ("if ((at_end ? back : front) >= need) return s;", "if ((at_end ? back : front) >= need - 1) return s;"),
    "units": ("s->len += n; s->units += FMN_STR(b)->units; s->data[s->len] = 0;", "s->len += n; s->data[s->len] = 0;"),
    "dropa": ("if (!fmn_sg_unique(a)) { fmn_ref r = fmn_str_append(a, b); fmn_drop(a); return r; }", "if (!fmn_sg_unique(a)) { fmn_ref r = fmn_str_append(a, b); return r; }"),
    "lrdrop": ("if (la >= lb) { r = fmn_str_append_l(a, b); fmn_drop(b); }", "if (la >= lb) { r = fmn_str_append_l(a, b); }"),
    "overlapcopy": ("memcpy(at_end ? s->data + n : s->data, s->data + (at_end ? n : n + k) - k, (size_t)k);", "memcpy(at_end ? s->data + n : s->data, s->data + n - k, (size_t)k);"),
    "overlapdrop": ("  fmn_drop(v);\n  if (fmn_sg_unique(p)) {", "  if (fmn_sg_unique(p)) {"),
    "overlapown": ("  fmn_drop(v);\n  if (fmn_sg_unique(p)) {", "  fmn_drop(v);\n  if (1) {"),
    "prependlen": ("s->data -= n; s->len += n; s->units += units;\n  memcpy(s->data, p, (size_t)n);", "s->len += n; s->units += units;\n  memcpy(s->data, p, (size_t)n);"),
    "joinlist": ("p->tag != 0u && fmn_is_unique(p);", "p->tag != 0u;"),
    "jointext": (" || !fmn_sg_unique(big->f0)", ""),
    "jointaken": ("big->f0 = fmn_nil();", ""),
    "joinfront": ("front = total;", "front = 0;"),
    "joinsep": ("o = fmn_us_put_str(fmn_us_put_str(o, sep), ((fmn_us_cell *)p)->f0);", "o = fmn_us_put_str(fmn_us_put_str(o, ((fmn_us_cell *)p)->f0), sep);"),
    # the compiler's side: a call that borrows both operands consumes one (what a wrong `dies` would write), and the reverse
    "call:consume_l": (r"= fmn_str_append\((v_\w+), ", r"= fmn_str_append_l(\1, "),
    "call:consume_r": (r"= fmn_str_append\(([^;]*), (v_\w+)\);", r"= fmn_str_append_r(\1, \2);"),
    "call:borrow": (r"fmn_str_append_lr\((\w+), (\w+)\)", r"fmn_str_append(\1, \2)"),
    "call:join": (r"= fmn_us_join\(([^;]*), (v_\w+)\);", r"= fmn_us_join_r(\1, \2);"),
    "call:nodup": (r"fmn_dup\((v_\w+)\);\n(  fmn_ref \w+ = \1;\n(?:.*\n){0,6}?.*fmn_str_append_)", r"\2"),
}


def plant(c, name, k):
    """the C with the fault; None when the text is not there (the fault does not apply to this program)"""
    old, new = FAULTS[name]
    if not name.startswith("call:"):
        return c.replace(old, new) if c.count(old) == 1 else None
    hits = list(re.finditer(old, c))
    hits = [m for m in hits if "static fmn_ref fmn_" not in c[c.rfind("\n", 0, m.start()) + 1:m.start()]]
    if not hits: return None
    m = hits[k % len(hits)]
    return c[:m.start()] + m.expand(new) + c[m.end():]


PRELUDE = '''module Fz exposing (main)


type alias R =
    { s : String, n : Int, t : String }


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( (), always Cmd.none (List.foldl (\\t k -> always (k + 1) (Debug.log (String.fromInt k) (t ()))) 0 tests) )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }


sum : String -> Int
sum s =
    String.foldl (\\c h -> modBy 1000003 (h * 31 + Char.toCode c)) 7 s


show : String -> String
show s =
    String.fromInt (String.length s) ++ ":" ++ String.left 5 s ++ "~" ++ String.right 5 s ++ "#" ++ String.fromInt (sum s)


showP : ( String, Int ) -> String
showP ( s, k ) =
    show s ++ "," ++ String.fromInt k


showQ : ( String, String ) -> String
showQ ( s, t ) =
    show s ++ "," ++ show t


showT : ( String, Int, String ) -> String
showT ( s, k, t ) =
    show s ++ "," ++ String.fromInt k ++ "," ++ show t


showR : R -> String
showR r =
    show r.s ++ "," ++ String.fromInt r.n ++ "," ++ show r.t


showL : List String -> String
showL l =
    String.fromInt (List.length l) ++ "[" ++ String.join "|" (List.map show l)


showM : Maybe String -> String
showM m =
    case m of
        Just s ->
            "J" ++ show s

        Nothing ->
            "N"


{-| a text that nothing else holds: short ones fit a pooled cell, long ones grow in place; some are not ASCII (the position cache) -}
mk : Int -> String
mk k =
    let
        unit =
            if modBy 3 k == 0 then
                "ab€déf中hi"

            else
                "abcdefghij"
    in
    String.fromInt k ++ String.repeat (modBy 9 k * modBy 7 k + modBy 4 k * 20) unit ++ String.fromChar (Char.fromCode (97 + modBy 26 k))


{-| no text grows without bound: the long ones are cut, at either end -}
lim : String -> String
lim s =
    if String.length s > 6000 then
        if modBy 2 (String.length s) == 0 then
            String.left 700 s

        else
            String.right 700 s

    else
        s


rot : String -> String
rot s =
    case String.uncons s of
        Just ( c, rest ) ->
            rest ++ String.fromChar c

        Nothing ->
            s


unc : String -> ( String, String )
unc s =
    case String.uncons s of
        Just ( c, rest ) ->
            ( String.fromChar c, rest )

        Nothing ->
            ( "", s )


mid : String -> String
mid s =
    String.slice 3 (String.length s - 2) s


ls : Int -> List String
ls k =
    List.map (\\i -> mk (k + i * 5)) (List.range 1 (2 + modBy 6 k))
'''

SHOW = {"S": "show", "I": "String.fromInt", "P": "showP", "Q": "showQ", "T": "showT", "R": "showR", "L": "showL", "M": "showM"}
ANN = {"S": "String", "I": "Int", "P": "( String, Int )", "Q": "( String, String )", "T": "( String, Int, String )", "R": "R", "L": "List String", "M": "Maybe String"}
ACCS = ["S", "S", "P", "P", "Q", "T", "R", "R", "L"]


class Gen:
    def __init__(self, seed):
        self.r = random.Random(seed); self.n = 0; self.funs = []      # (name, [param types], result type)
        self.steps = {}                                                # acc type -> [names of String -> acc -> acc]

    def v(self, base="v"):
        self.n += 1; return "%s%d" % (base, self.n)

    def pick(self, env, t):
        c = [n for n, ty in env if ty == t]
        return self.r.choice(c) if c else None

    # an expression of type t on one line. d: the depth left
    def e(self, t, env, d):
        r = self.r; x = self.pick(env, t)
        if d <= 0 or r.random() < 0.12:
            if x and r.random() < 0.85: return x
            return self.leaf(t, env)
        return getattr(self, "e" + t)(env, d - 1)

    def leaf(self, t, env):
        r = self.r
        if t == "S":
            for ty, f in r.sample([("P", "Tuple.first %s"), ("Q", "Tuple.second %s"), ("R", "%s.s"), ("R", "%s.t"), ("M", "Maybe.withDefault \"m\" %s")], 5):
                x = self.pick(env, ty)
                if x and r.random() < 0.5: return "(" + f % x + ")" if " " in f else f % x
            return r.choice(['"x"', '", "', '"é"', '""', "(mk %d)" % r.randrange(400), "(mk %d)" % r.randrange(400)])
        if t == "I":
            x = self.pick(env, "S")
            return "(String.length %s)" % x if x and r.random() < 0.5 else str(r.randrange(9))
        if t == "P": return "( %s, %s )" % (self.leaf("S", env), self.leaf("I", env))
        if t == "Q": return "( %s, %s )" % (self.leaf("S", env), self.leaf("S", env))
        if t == "T": return "( %s, %s, %s )" % (self.leaf("S", env), self.leaf("I", env), self.leaf("S", env))
        if t == "R": return "{ s = %s, n = %s, t = %s }" % (self.leaf("S", env), self.leaf("I", env), self.leaf("S", env))
        if t == "L": return r.choice(["[]", "(ls %d)" % r.randrange(60), "[ %s, %s ]" % (self.leaf("S", env), self.leaf("S", env))])
        return r.choice(["Nothing", "(Just %s)" % self.leaf("S", env)])

    def call(self, t, env, d):
        c = [f for f in self.funs if f[2] == t]
        if not c: return None
        name, ps, _ = self.r.choice(c)
        return "(%s %s)" % (name, " ".join(self.e(p, env, d) for p in ps))

    def cond(self, env, d):
        r = self.r; k = r.randrange(6)
        if k == 0: return "String.length %s > %d" % (self.e("S", env, d), r.choice([3, 200, 216, 300, 900]))
        if k == 1: return "modBy 2 %s == 0" % self.e("I", env, d)
        if k == 2: return "String.startsWith %s %s" % (self.e("S", env, 0), self.e("S", env, d))
        if k == 3: return "String.endsWith %s %s" % (self.e("S", env, 0), self.e("S", env, d))
        if k == 4: return "String.contains \"j1\" %s" % self.e("S", env, d)
        return "%s < %s" % (self.e("I", env, d), self.e("I", env, d))

    def common(self, t, env, d):
        """the forms that every type has: if, let, case on a struct, a call, a fold"""
        r = self.r; k = r.randrange(7)
        if k == 0: return "(if %s then %s else %s)" % (self.cond(env, d), self.e(t, env, d), self.e(t, env, d))
        if k == 1:
            ty = r.choice(["S", "S", "P", "R", "L", "Q"]); x = self.v()
            return "(let %s = %s in %s)" % (x, self.e(ty, env, d), self.e(t, env + [(x, ty)], d))
        if k == 2:
            a, b, c = self.v(), self.v(), self.v(); ty = r.choice(["P", "Q", "T", "R"])
            pat, more = {"P": ("( %s, %s )" % (a, b), [(a, "S"), (b, "I")]), "Q": ("( %s, %s )" % (a, b), [(a, "S"), (b, "S")]),
                         "T": ("( %s, %s, %s )" % (a, b, c), [(a, "S"), (b, "I"), (c, "S")]), "R": ("{ s, n, t }", None)}[ty]
            if more is None:
                if any(n in ("s", "n", "t") for n, _ in env): return None
                more = [("s", "S"), ("n", "I"), ("t", "S")]
            if r.random() < 0.25 and ty != "R":
                p = self.v(); pat = "(%s as %s)" % (pat, p); more = more + [(p, ty)]
            return "(case %s of %s -> %s)" % (self.e(ty, env, d), pat, self.e(t, env + more, d))
        if k == 3: return self.call(t, env, d)
        if k == 4: return self.fold(t, env, d)
        if k == 5 and t in self.steps and r.random() < 0.7:
            f = r.choice(self.steps[t])
            if r.random() < 0.3:      # the step function partly applied, then called (attack 11)
                g = self.v("g")
                return "(let %s = %s %s in %s (%s))" % (g, f, self.e("S", env, d), g, self.e(t, env, d))
            return "(%s %s %s %s)" % (r.choice(["List.foldl", "List.foldl", "List.foldr"]), f, self.e(t, env, d), self.e("L", env, d))
        return None

    def fold(self, t, env, d):
        """a fold with a lambda that takes the accumulator apart"""
        r = self.r; x = self.v("x"); a, b, c = self.v("a"), self.v("b"), self.v("c")
        if t == "I": return "(List.foldl (\\%s %s -> %s + String.length %s) %s %s)" % (x, a, a, self.e("S", env + [(x, "S")], 1), self.e("I", env, d), self.e("L", env, d))
        if t == "M": return None
        pat, more = {"S": (a, [(a, "S")]), "L": (a, [(a, "L")]), "P": ("( %s, %s )" % (a, b), [(a, "S"), (b, "I")]), "Q": ("( %s, %s )" % (a, b), [(a, "S"), (b, "S")]),
                     "T": ("( %s, %s, %s )" % (a, b, c), [(a, "S"), (b, "I"), (c, "S")]), "R": (a, [(a, "R")])}[t]
        if t in "PQT" and r.random() < 0.3: pat, more = a, [(a, t)]
        body = self.e(t, env + [(x, "S")] + more, min(d, 2))
        return "(%s (\\%s %s -> %s) %s %s)" % (r.choice(["List.foldl", "List.foldl", "List.foldr"]), x, pat, body, self.e(t, env, d), self.e("L", env, d))

    def eS(self, env, d):
        r = self.r; k = r.randrange(30); S = lambda dd=d: self.e("S", env, dd)
        if k < 9: return "(%s ++ %s)" % (S(), S())
        if k < 12: return "(String.concat [ %s ])" % ", ".join(S() for _ in range(r.randrange(1, 5)))
        if k < 15: return "(String.join %s [ %s ])" % (S(0) if r.random() < 0.8 else S(), ", ".join(S() for _ in range(r.randrange(1, 5))))
        if k == 15: return "(String.join %s %s)" % (S(0), self.e("L", env, d))
        if k == 16: return "(String.concat %s)" % self.e("L", env, d)
        if k < 20: return "(%s %s)" % (r.choice(["String.dropLeft %d" % r.choice([1, 3, 40]), "String.right %d" % r.choice([1, 250, 300, 600]), "String.left %d" % r.choice([2, 230, 500]),
                                                   "String.dropRight 2", "String.trim", "String.trimLeft", "mid", "rot", "lim", "String.reverse", "String.slice 2 9", "String.cons 'q'"]), S())
        if k == 20: return "(String.fromInt %s)" % self.e("I", env, d)
        if k == 21: return "(String.foldl (\\ch acc_ -> acc_ ++ String.fromChar ch) %s (String.left 4 %s))".replace("acc_", self.v("h")).replace("ch", self.v("c")) % (S(), S())
        if k == 22:
            x = self.pick(env, "R")
            if x: return r.choice(["%s.s", "%s.t"]) % x
        if k == 23: return "(Maybe.withDefault %s %s)" % (S(), self.e("M", env, d))
        if k == 24: return "(Tuple.first (unc %s))" % S() if r.random() < 0.5 else "(Tuple.second (unc %s))" % S()
        if k == 25: return "(Tuple.first %s)" % self.e("P", env, d) if r.random() < 0.5 else "(Tuple.second %s)" % self.e("Q", env, d)
        if k == 26: return "(String.repeat %d %s)" % (r.randrange(3), S(1))
        return self.common("S", env, d) or self.leaf("S", env)

    def eI(self, env, d):
        r = self.r; k = r.randrange(8)
        if k < 3: return "(String.length %s)" % self.e("S", env, d)
        if k == 3: return "(%s + %s)" % (self.e("I", env, d), self.e("I", env, d))
        if k == 4: return "(List.length %s)" % self.e("L", env, d)
        if k == 5: return "(Tuple.second %s)" % self.e("P", env, d)
        return self.common("I", env, d) or self.leaf("I", env)

    def eP(self, env, d):
        r = self.r; k = r.randrange(8)
        if k < 4: return "( %s, %s )" % (self.e("S", env, d), self.e("I", env, d)) if r.random() < 0.8 else "( %s, %s )" % tuple(reversed([self.e("I", env, d), self.e("S", env, d)]))
        if k == 4:
            a = self.v("a"); return "(Tuple.mapFirst (\\%s -> %s) %s)" % (a, self.e("S", env + [(a, "S")], d), self.e("P", env, d))
        return self.common("P", env, d) or self.leaf("P", env)

    def eQ(self, env, d):
        r = self.r; k = r.randrange(8)
        if k < 4: return "( %s, %s )" % (self.e("S", env, d), self.e("S", env, d))
        if k == 4: return "(unc %s)" % self.e("S", env, d)
        return self.common("Q", env, d) or self.leaf("Q", env)

    def eT(self, env, d):
        if self.r.randrange(8) < 5: return "( %s, %s, %s )" % (self.e("S", env, d), self.e("I", env, d), self.e("S", env, d))
        return self.common("T", env, d) or self.leaf("T", env)

    def eR(self, env, d):
        r = self.r; k = r.randrange(10); x = self.pick(env, "R")
        if k < 3: return "{ s = %s, n = %s, t = %s }" % (self.e("S", env, d), self.e("I", env, d), self.e("S", env, d))
        if k < 7 and x:
            fs = r.sample(["s", "t", "n"], r.randrange(1, 4))
            return "{ %s | %s }" % (x, ", ".join("%s = %s" % (f, self.e("I" if f == "n" else "S", env, d)) for f in sorted(fs)))
        return self.common("R", env, d) or self.leaf("R", env)

    def eL(self, env, d):
        r = self.r; k = r.randrange(12)
        if k < 3: return "[ %s ]" % ", ".join(self.e("S", env, d) for _ in range(r.randrange(1, 5)))
        if k < 5: return "(%s :: %s)" % (self.e("S", env, d), self.e("L", env, d))
        if k == 5:
            x = self.v("y"); return "(List.map (\\%s -> %s) %s)" % (x, self.e("S", env + [(x, "S")], d), self.e("L", env, d))
        if k == 6: return "(%s ++ %s)" % (self.e("L", env, d), self.e("L", env, d))
        if k == 7: return "(%s %s)" % (r.choice(["List.reverse", "List.take 3", "List.drop 1"]), self.e("L", env, d)) if r.random() < 0.6 else "(%s (String.left 60 %s))" % (r.choice(["String.split \"j\"", "String.words", "String.lines"]), self.e("S", env, d))
        if k == 8: return "(List.repeat %d %s)" % (r.randrange(4), self.e("S", env, d))
        return self.common("L", env, d) or self.leaf("L", env)

    def eM(self, env, d):
        r = self.r; k = r.randrange(6)
        if k < 2: return "(Just %s)" % self.e("S", env, d)
        if k == 2: return "(List.head %s)" % self.e("L", env, d)
        if k == 3:
            a = self.v("a"); return "(Maybe.map (\\%s -> %s) %s)" % (a, self.e("S", env + [(a, "S")], d), self.e("M", env, d))
        return self.common("M", env, d) or self.leaf("M", env)

    # the body of a function: some lines with if, case and let at the top, where the result positions are
    def body(self, t, env, d, ind):
        r = self.r; pad = "    " * ind; k = r.randrange(10)
        if d > 0 and k < 2:
            return "%sif %s then\n%s\n\n%selse\n%s" % (pad, self.cond(env, 1), self.body(t, env, d - 1, ind + 1), pad, self.body(t, env, d - 1, ind + 1))
        if d > 0 and k == 2:
            a, b = self.v(), self.v()
            return "%scase String.uncons %s of\n%s    Just ( %s, %s ) ->\n%s\n\n%s    Nothing ->\n%s" % (
                pad, self.e("S", env, 1), pad, a, b, self.body(t, env + [(b, "S")], d - 1, ind + 2), pad, self.body(t, env, d - 1, ind + 2))
        if d > 0 and k == 3:
            m = self.pick(env, "M"); a = self.v()
            if m: return "%scase %s of\n%s    Just %s ->\n%s\n\n%s    Nothing ->\n%s" % (pad, m, pad, a, self.body(t, env + [(a, "S")], d - 1, ind + 2), pad, self.body(t, env, d - 1, ind + 2))
        if d > 0 and k == 4:
            ty = r.choice(["S", "P", "R", "L", "Q", "T"]); x = self.v()
            return "%slet\n%s    %s =\n%s        %s\n%sin\n%s" % (pad, pad, x, pad, self.e(ty, env, 2), pad, self.body(t, env + [(x, ty)], d - 1, ind))
        if d > 0 and k == 5:
            ty = r.choice(["P", "Q", "T"]); x = self.pick(env, ty); a, b, c = self.v(), self.v(), self.v()
            if x:
                pat, more = {"P": ("( %s, %s )" % (a, b), [(a, "S"), (b, "I")]), "Q": ("( %s, %s )" % (a, b), [(a, "S"), (b, "S")]), "T": ("( %s, %s, %s )" % (a, b, c), [(a, "S"), (b, "I"), (c, "S")])}[ty]
                form = r.randrange(2)
                if form == 0: return "%scase %s of\n%s    %s ->\n%s" % (pad, x, pad, pat, self.body(t, env + more, d - 1, ind + 2))
                return "%slet\n%s    %s =\n%s        %s\n%sin\n%s" % (pad, pad, pat, pad, x, pad, self.body(t, env + more, d - 1, ind))
        return pad + self.e(t, env, r.choice([1, 2, 2, 3]))

    def params(self, types):
        """parameter patterns and the variables they bind"""
        pats, env = [], []
        for t in types:
            a, b, c = self.v("p"), self.v("p"), self.v("p"); k = self.r.randrange(4)
            if t in "PQT" and k < 2:
                names = [a, b, c][:3 if t == "T" else 2]; tys = {"P": "SI", "Q": "SS", "T": "SIS"}[t]
                pat = "( %s )" % ", ".join(names); env += list(zip(names, tys))
                if k == 1:
                    w = self.v("w"); pat = "(%s as %s)" % (pat, w); env.append((w, t))
                pats.append(pat)
            else: pats.append(a); env.append((a, t))
        return pats, env

    def module(self):
        r = self.r; out = [PRELUDE]
        for i in range(r.randrange(5, 10)):
            kind = r.randrange(4); name = "f%d" % i
            if kind == 0:                                        # a step function: String -> acc -> acc
                acc = r.choice(ACCS); types = ["S", acc]; res = acc
            elif kind == 1:                                      # a loop of its own
                acc = r.choice(ACCS); types = ["I", acc, "S"]; res = acc
            else:
                types = [r.choice("SSSPQTRLM") for _ in range(r.randrange(1, 4))]; res = r.choice("SSSPQTRL")
            pats, env = self.params(types)
            if kind == 1:
                n = pats[0]
                step = self.e(res, env, 2)
                text = "    if %s <= 0 then\n        %s\n\n    else\n        %s (%s - 1) %s %s" % (n, self.e(res, env, 1), name, n, step, "(lim %s)" % self.e("S", env, 1))
            else: text = self.body(res, env, 2, 1)
            out.append("\n\n%s : %s\n%s %s =\n%s\n" % (name, " -> ".join(ANN[t] for t in types + [res]), name, " ".join(pats), text))
            self.funs.append((name, types, res))
            if kind == 0: self.steps.setdefault(acc, []).append(name)
        tests = []
        for name, types, res in self.funs:
            loop = types[0] == "I" and len(types) == 3
            for form in range(4):
                vs = [self.v("t") for _ in types]; binds = []
                for x, t in zip(vs, types):
                    binds.append((x, str(r.choice([0, 1, 2, 5, 9, 14])) if t == "I" and loop else self.e(t, [], 2) if r.random() < 0.5 else self.leaf(t, [])))
                if form == 2:                                    # one value in two arguments
                    for t in set(types):
                        same = [x for x, ty in zip(vs, types) if ty == t]
                        if len(same) > 1: binds = [(x, same[0]) if x in same[1:] else (x, e) for x, e in binds]
                if form == 3:                                    # a text and views of it
                    ss = [x for x, ty in zip(vs, types) if ty == "S"]
                    if len(ss) > 1: binds = [(x, "%s %s" % (r.choice(["String.dropLeft 2", "String.right 280", "String.dropLeft 1"]), ss[0])) if x in ss[1:] else (x, e) for x, e in binds]
                    elif ss and any(t in "PQTR" for t in types):
                        o = next(x for x, ty in zip(vs, types) if ty in "PQTR"); ty = types[vs.index(o)]; view = "String.dropLeft 1 " + ss[0]
                        binds = [(x, {"P": "( %s, 3 )", "Q": "( %s, %s )" % ("%s", ss[0]), "T": "( %s, 1, %s )" % ("%s", ss[0]), "R": "{ s = %s, n = 2, t = %s }" % ("%s", ss[0])}[ty] % ("(%s)" % view)) if x == o else (x, e) for x, e in binds]
                call = "%s %s" % (name, " ".join(vs))
                if form == 0: shown = "%s (%s)" % (SHOW[res], call)                                   # the arguments die in the call
                else: shown = "String.join \";\" ([ %s (%s) ] ++ [ %s ])" % (SHOW[res], call, ", ".join("%s %s" % (SHOW[t], x) for x, t in zip(vs, types)))
                lets = "".join("\n                %s =\n                    %s\n" % b for b in binds)
                tests.append("\\_ ->\n            let%s            in\n            %s" % (lets, shown))
        out.append("\n\ntests : List (() -> String)\ntests =\n    [ %s\n    ]\n" % "\n    , ".join(tests))
        return "".join(out)


def sh(cmd, timeout=60, **kw):
    try:
        p = subprocess.run(cmd, capture_output=True, timeout=timeout, **kw)
        return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        return None, "", "timeout"


def one(seed, a, env, tmp):
    """(verdict, detail): ok, FAIL, skip"""
    d = os.path.join(tmp, "s%d" % seed); os.makedirs(d + "/src"); os.makedirs(d + "/ref/src")
    text = Gen(seed).module()
    for x in (d, d + "/ref"): shutil.copy(HERE + "/elm.json", x)
    open(d + "/src/Fz.fmn", "w").write(text); open(d + "/ref/src/Fz.elm", "w").write(text)
    rc, so, se = sh([a.elm_ref, "make", "src/Fz.elm", "--output=m.js"], cwd=d + "/ref", env=env)
    if rc != 0: return "skip", "elm: " + (so + se)[-300:].replace("\n", " | ")
    rc, want, se = sh(["node", "--stack-size=4000", "-e", "require('./m.js').Elm.Fz.init()"], 40, cwd=d + "/ref", env=env)
    if rc != 0: return "skip", "node: exit %s %s" % (rc, se[-200:].replace("\n", " | "))
    want = "".join(l for l in want.splitlines(True) if not l.startswith("Compiled in DEV mode"))

    def make(tag, **more):
        rc, so, se = sh([a.elm, "make", "src/Fz.fmn", "--output=%s.c" % tag, "--rc"], 120, cwd=d, env=dict(env, **more))
        return None if rc == 0 else re.sub(r"(Verifying|Compiling|Success)[^\n]*", "", so + se)[-500:].replace("\n", " | ")

    def run(tag, what, cc, fl):
        exe = "./%s.%s" % (tag, what)
        rc, so, se = sh([os.environ["WASI_SDK_PATH"] + "/bin/clang"] + CC + fl + [tag + ".c", "-o", exe, "-lm", "-Wl,--stack-first", "-Wl,-z,stack-size=8388608"] if cc == "wasm" else [cc] + CC + fl + [tag + ".c", "-o", exe, "-lm", "-lpthread"], 300, cwd=d)
        if rc != 0: return "build", "", se[-300:]
        rc, so, se = sh(["wasmtime", exe] if cc == "wasm" else [exe], 60, cwd=d, env=env)
        if rc != 0: return "exit %s" % rc, so, se
        if so != want:
            i = next((k for k, (x, y) in enumerate(zip(so.splitlines(), want.splitlines())) if x != y), None)
            return "differs", so, "%d lines of %d" % (so.count("\n"), want.count("\n")) if i is None else "line %d: %s WANT %s" % (i, so.splitlines()[i][:200], want.splitlines()[i][:200])
        if what == "drop" and not re.search(r"0 bad, 0 live after the free", se): return "bad objects", so, se[-300:]
        if " live 0 " not in se: return "live", so, se[-300:]
        return None, so, ""

    err = make("off", FIRMIANA_NO_STRGROW="1")
    if err: return "FAIL", "off compiles: " + err
    bad, _, det = run("off", "tcc", "tcc", [])
    if bad: return ("skip", "the C without STR-4: %s %s" % (bad, det[-200:].replace("\n", " | "))) if bad.startswith("exit") and "differs" not in bad else ("FAIL", "off tcc: %s %s" % (bad, det))
    err = make("on")
    if err: return "FAIL", "on compiles: " + err
    c = open(d + "/on.c").read()
    if a.fault:
        c2 = plant(c, a.fault, seed)
        if c2 is None or c2 == c: return "skip", "the fault does not apply"
        open(d + "/on.c", "w").write(c2)
    jobs = [("on", "tcc", "tcc", []), ("on", "asan", "clang", SAN), ("on", "drop", "tcc", ["-DFMN_DROP_ALL"])]
    if seed % 4 == 0 and not a.fault:
        for tag, sw in (("p3", "FIRMIANA_NO_STRGROW_PARAMS"), ("p4", "FIRMIANA_NO_STRGROW_PARTS")):
            err = make(tag, **{sw: "1"})
            if err: return "FAIL", "%s compiles: %s" % (tag, err)
            jobs += [(tag, "asan", "clang", SAN)]
        jobs.append(("on", "clang", "clang", ["-O2"]))
        if os.environ.get("WASI_SDK_PATH"): jobs.append(("on", "wasm", "wasm", ["-O1"]))
    fails = []
    for tag, what, cc, fl in jobs:
        bad, _, det = run(tag, what, cc, fl)
        if bad: fails.append("%s %s: %s %s" % (tag, what, bad, det[-600:].replace("\n", " | ")))
    grew = sum(c.count(k) for k in ("= fmn_str_append_l(", "= fmn_str_append_r(", "fmn_str_append_lr(", "= fmn_us_join_r(", "return fmn_str_append_", "return fmn_us_join_r("))
    return ("FAIL", " ;; ".join(fails)) if fails else ("ok", str(grew))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--seeds", default="1-20"); ap.add_argument("--minutes", type=float); ap.add_argument("--fault"); ap.add_argument("--keep"); ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--print", type=int)
    a = ap.parse_args()
    if a.print is not None: print(Gen(a.print).module()); return 0
    a.elm = os.path.abspath(a.elm); a.elm_ref = os.path.abspath(a.elm_ref)
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env["ELM_HOME"] = os.path.abspath(a.elm_home); env["ASAN_OPTIONS"] = "detect_leaks=1"
    lo, hi = (int(x) for x in a.seeds.split("-")) if "-" in a.seeds else (int(a.seeds), int(a.seeds))
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="fz-", dir=a.keep or os.environ.get("TMPDIR")); count = {"ok": 0, "FAIL": 0, "skip": 0}; calls = 0; start = time.monotonic()

    def task(seed):
        if a.minutes and time.monotonic() - start > a.minutes * 60: return seed, "late", ""
        try: v, det = one(seed, a, env, tmp)
        except Exception as x: v, det = "FAIL", "the script: %r" % x
        if v == "ok": shutil.rmtree(os.path.join(tmp, "s%d" % seed), ignore_errors=True)
        return seed, v, det

    with cf.ThreadPoolExecutor(a.j) as ex:
        for seed, v, det in ex.map(task, range(lo, hi + 1)):
            if v == "late": continue
            count[v] += 1
            if v == "ok": calls += int(det)
            else: print("%s seed %d: %s" % (v, seed, det), flush=True)
    if not a.keep and not count["FAIL"]: shutil.rmtree(tmp, ignore_errors=True)
    if a.fault: print("str4-fuzz fault %s: found by %d of %d seeds where it applies" % (a.fault, count["FAIL"], count["FAIL"] + count["ok"]))
    print("str4-fuzz: %d ok, %d failures, %d skipped (%d consuming calls in the programs that passed)%s" % (count["ok"], count["FAIL"], count["skip"], calls, "" if not count["FAIL"] else "; kept in " + tmp))
    return 1 if count["FAIL"] and not a.fault else 0


if __name__ == "__main__": sys.exit(main())
