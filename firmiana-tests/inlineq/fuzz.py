#!/usr/bin/env python3
"""FIX-samename: random programs that bind few names again and again in places where Elm allows it (siblings, the scrutinee of a `case`
and its branches), around known constructors, which Firmiana.Mono.Inline takes apart. Output of the C builds (--rc, --no-rc; ASan/UBSan with 0
live objects for --rc) against Elm 0.19.3. By hand, not a gate step.

usage: fuzz.py --elm BIN --elm-home DIR [--ref ELM0193] [--seeds 1-50] [--defs 25] [--depth 5] [--keep DIR]
Exit 1 when a program differs."""
import argparse, os, random, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, RT, SAN, WS, node, project      # noqa: E402

POOL = ["r", "s", "x", "y", "n", "t"]
HEAD = '''module %s exposing (main)


type W
    = A Int
    | B String
    | C { name : String, size : Int }
    | D { name : String, corner : Bool, more : List Int }
    | E Int String
    | F W2 Int
    | G


type W2
    = P Int Int
    | Q String { name : String, size : Int }
    | Z


wrap : Int -> W
wrap n =
    if n > 5 then
        A n

    else
        E n (String.fromInt n)


wrap2 : Maybe String -> W2
wrap2 m =
    case m of
        Just s ->
            Q s { name = s, size = 1 }

        Nothing ->
            Z


'''
CTORS = {"W": [("A", ["Int"]), ("B", ["String"]), ("C", ["R1"]), ("D", ["R2"]), ("E", ["Int", "String"]), ("F", ["W2", "Int"]), ("G", [])],
         "W2": [("P", ["Int", "Int"]), ("Q", ["String", "R1"]), ("Z", [])],
         "Maybe Int": [("Just", ["Int"]), ("Nothing", [])], "Maybe String": [("Just", ["String"]), ("Nothing", [])]}


class Gen:
    def __init__(self, seed): self.r = random.Random(seed)

    def name(self, scope):
        free = [n for n in POOL if n not in scope]
        return self.r.choice(free) if free else None

    def leaf(self, t, sc):
        r = self.r
        vs = [n for n, u in sc.items() if u == t]
        if vs and r.random() < 0.75: return r.choice(vs)
        recs = [n for n, u in sc.items() if u in ("R1", "R2")]
        if t == "Int":
            rs = [n for n, u in sc.items() if u == "R1"]
            if rs and r.random() < 0.6: return r.choice(rs) + ".size"
            return str(r.randint(0, 9))
        if t == "String":
            if recs and r.random() < 0.6: return r.choice(recs) + ".name"
            return '"%s"' % r.choice("abcdefg")
        if t == "Bool": return r.choice(["True", "False"] + [n + ".corner" for n, u in sc.items() if u == "R2"])
        if t == "R1": return '{ name = "%s", size = %d }' % (r.choice("hijk"), r.randint(0, 9))
        if t == "R2": return '{ name = "%s", corner = %s, more = [ %d ] }' % (r.choice("lmno"), r.choice(["True", "False"]), r.randint(0, 9))
        return r.choice({"W": ["A 3", 'B "w"', "G", 'E 4 "v"', "wrap 7"], "W2": ["P 1 2", "Z", 'wrap2 (Just "u")'], "Maybe Int": ["Just 8", "Nothing"], "Maybe String": ['Just "q"', "Nothing"]}[t])

    def e(self, t, sc, d, ind):
        """an expression of type t in parentheses (or an atom); multi-line text indented at `ind`"""
        r = self.r
        if d <= 0: return "(" + self.leaf(t, sc) + ")"
        k = r.random()
        pad = "\n" + " " * (ind + 4)
        if k < 0.34: return self.case(t, sc, d, ind)
        if k < 0.44: return self.case2(t, sc, d, ind)
        if k < 0.54:
            n = self.name(sc)
            if n:
                u = r.choice(["Int", "String", "R1", "R2", "W", "Maybe Int"])
                return "(\n" + " " * ind + "let" + pad + n + " =" + pad + "    " + self.e(u, {**sc, n: "reserved"}, d - 1, ind + 8) + "\n" + " " * ind + "in" + pad + self.e(t, {**sc, n: u}, d - 1, ind + 4) + ")"
        if k < 0.62:
            return "(if " + self.e("Int", sc, d - 2, ind + 4) + " > " + str(r.randint(0, 6)) + " then" + pad + self.e(t, sc, d - 1, ind + 4) + pad[:-4] + " else" + pad + self.e(t, sc, d - 1, ind + 4) + ")"
        if k < 0.68:
            n = self.name(sc)
            if n:
                u = r.choice(["Int", "String", "R1", "W"])
                return "((\\" + n + " ->" + pad + self.e(t, {**sc, n: u}, d - 1, ind + 4) + ")" + pad + self.e(u, sc, d - 1, ind + 4) + ")"
        if t in CTORS:
            c, ts = r.choice(CTORS[t])
            return "(" + c + "".join(pad + self.e(u, sc, d - 1, ind + 4) for u in ts) + ")"
        if t == "R1": return "({ name = " + self.e("String", sc, d - 1, ind + 4) + pad + ", size = " + self.e("Int", sc, d - 1, ind + 4) + " })"
        if t == "R2": return "({ name = " + self.e("String", sc, d - 1, ind + 4) + pad + ", corner = " + self.e("Bool", sc, d - 1, ind + 4) + pad + ", more = [ " + self.e("Int", sc, d - 1, ind + 4) + " ] })"
        n = self.name(sc)
        if t == "Int":
            if n and r.random() < 0.3:
                return "(List.sum (List.map (\\" + n + " ->" + pad + self.e("Int", {**sc, n: "Int"}, d - 1, ind + 4) + ")" + pad + "[ 1, " + self.e("Int", sc, d - 1, ind + 4) + " ]))"
            if r.random() < 0.3: return "(String.length " + self.e("String", sc, d - 1, ind + 4) + ")"
            return "(modBy 97 (" + self.e("Int", sc, d - 1, ind + 4) + pad + r.choice(["+ 3 *", "- 2 *", "+"]) + " " + self.e("Int", sc, d - 1, ind + 4) + "))"
        if t == "String":
            if n and r.random() < 0.3:
                return "(String.concat (List.map (\\" + n + " ->" + pad + self.e("String", {**sc, n: "String"}, d - 1, ind + 4) + ")" + pad + '[ "1", ' + self.e("String", sc, d - 1, ind + 4) + " ]))"
            if r.random() < 0.3: return "(String.fromInt " + self.e("Int", sc, d - 1, ind + 4) + ")"
            return "(" + self.e("String", sc, d - 1, ind + 4) + pad + "++ " + self.e("String", sc, d - 1, ind + 4) + ")"
        return "(" + self.e("Int", sc, d - 1, ind + 4) + " == " + self.e("Int", sc, d - 1, ind + 4) + ")"

    def pat(self, u, sc, atom):
        """a pattern of one constructor of u and the variables it binds"""
        c, ts = u
        new, ps = {}, []
        for t in ts:
            n = self.name({**sc, **new}) if self.r.random() < 0.85 else None
            if n: new[n] = t; ps.append(n)
            else: ps.append("_")
        p = " ".join([c] + ps)
        return ("(" + p + ")" if atom and ts else p), new

    def case(self, t, sc, d, ind):
        r = self.r
        u = r.choice(["W", "W", "W2", "Maybe Int", "Maybe String"])
        pad = "\n" + " " * (ind + 4)
        out = "(\n" + " " * ind + "case" + pad + self.e(u, sc, d - 1, ind + 4) + "\n" + " " * ind + "of"
        cs = list(CTORS[u]); r.shuffle(cs)
        few = r.randint(1, len(cs))
        for c in cs[:few]:
            p, new = self.pat(c, sc, False)
            out += pad + p + " ->" + pad + "    " + self.e(t, {**sc, **new}, d - 1, ind + 8) + "\n"
        if few < len(cs): out += pad + "_ ->" + pad + "    " + self.e(t, sc, d - 2, ind + 8) + "\n"
        return out + " " * ind + ")"

    def case2(self, t, sc, d, ind):
        r = self.r
        pad = "\n" + " " * (ind + 4)
        us = [r.choice(["W", "W2", "Maybe Int"]), r.choice(["W", "Maybe String", "W2"])]
        p1, n1 = self.pat(r.choice(CTORS[us[0]]), sc, True)
        p2, n2 = self.pat(r.choice(CTORS[us[1]]), {**sc, **n1}, True)
        return ("(\n" + " " * ind + "case" + pad + "( " + self.e(us[0], sc, d - 1, ind + 6) + pad + ", " + self.e(us[1], sc, d - 1, ind + 6) + pad + ")" + "\n" + " " * ind + "of"
                + pad + "( " + p1 + ", " + p2 + " ) ->" + pad + "    " + self.e(t, {**sc, **n1, **n2}, d - 1, ind + 8) + "\n"
                + pad + "_ ->" + pad + "    " + "(" + self.leaf(t, sc) + ")" + "\n" + " " * ind + ")")

    def module(self, name, defs, depth):
        out = HEAD % name
        for i in range(defs):
            out += "f%d : Int -> Maybe String -> W -> String\nf%d a b c =\n    %s\n\n\n" % (i, i, self.e("String", {"a": "Int", "b": "Maybe String", "c": "W"}, self.r.randint(2, depth), 4))
        args = ['1 (Just "ab") (A 2)', '9 Nothing (C { name = "cc", size = 5 })', '4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })', '0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)']
        out += "main : Program () () ()\nmain =\n    Platform.worker\n        { init =\n            \\_ ->\n                let\n                    _ =\n                        Debug.log \"out\"\n                            [ "
        out += "\n                            , ".join("f%d %s" % (i, x) for i in range(defs) for x in args)
        return out + "\n                            ]\n                in\n                ( (), Cmd.none )\n        , update = \\_ m -> ( m, Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193")); ap.add_argument("--seeds", default="1-50")
    ap.add_argument("--defs", type=int, default=25); ap.add_argument("--depth", type=int, default=5); ap.add_argument("--keep")
    a = ap.parse_args()
    elm, ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home)); env.pop("FIRMIANA_HOME", None)
    lo, hi = (a.seeds + "-" + a.seeds).split("-")[:2]
    bad = ok = 0
    with tempfile.TemporaryDirectory(prefix="samename-", dir=os.environ.get("TMPDIR") or os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        for seed in range(int(lo), int(hi) + 1):
            name = "Fz%d" % seed
            src = os.path.join(tmp, name + ".elm"); d = os.path.join(tmp, "p" + name)
            open(src, "w").write(Gen(seed).module(name, a.defs, a.depth))
            project(d, [src])
            def make(exe, *more): return subprocess.run([exe, "make", "src/%s.elm" % name, *more], cwd=d, env=env, capture_output=True, text=True)
            why = None
            p = make(ref, "--output=x.js")
            if p.returncode: why = "Elm: " + (p.stdout + p.stderr)[-900:]
            else:
                want = "".join(l for l in node(d, "x.js", name, env).stdout.splitlines(True) if l.startswith("out"))
                for mode, flags in (("--rc", ["-O1"] + SAN), ("--rc", ["-O2"]), ("--no-rc", ["-O1"])):
                    p = make(elm, "--output=m.c", mode)
                    if p.returncode: why = "%s compiler: %s" % (mode, (p.stdout + p.stderr)[-900:]); break
                    b = subprocess.run(["gcc", "-w", "-ffp-contract=off", *flags, "-I", RT, "m.c", "-o", "m", "-lm"], cwd=d, capture_output=True, text=True)
                    if b.returncode: why = "%s gcc: %s" % (mode, "\n".join(l for l in b.stderr.splitlines() if "error" in l)[:900]); break
                    q = subprocess.run(CAP + ["./m"], cwd=d, capture_output=True, text=True)
                    got = "".join(l for l in q.stdout.splitlines(True) if l.startswith("out"))
                    if q.returncode or got != want: why = "%s %s: exit %d, output %s %s" % (mode, flags[0], q.returncode, "equal" if got == want else "differs", q.stderr[:600]); break
                    if "-fsanitize" in " ".join(flags) and " live 0 " not in q.stderr: why = "%s: not 0 live: %s" % (mode, q.stderr[-300:]); break
            if why:
                bad += 1; print("FAIL seed %d: %s" % (seed, why), flush=True)
                if a.keep: os.makedirs(a.keep, exist_ok=True); shutil.copy(src, a.keep)
            else: ok += 1
            shutil.rmtree(d, ignore_errors=True)
    print("inlineq fuzz: %d ok, %d failures" % (ok, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
