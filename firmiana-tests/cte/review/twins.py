#!/usr/bin/env python3
"""twins.py -- H22-3 review, question 5: the kernel modules Eval/Text and Eval/Real of the Haskell compiler (run by runghc) and their
twins in firmiana-tools/t5/kernel (compiled with --elm and FIRMIANA_NO_CTE=1), every exported function on the same arguments, output compared
line by line. Floats go in and come out as the two halves of their bits (Haskell) or as an exact text, so a difference of one bit is seen.
  python3 firmiana-tests/cte/review/twins.py --elm BIN --elm-home DIR --work DIR"""
import argparse, json, os, random, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
sys.path.insert(0, os.path.dirname(HERE))
import run as cterun  # noqa: E402
sys.path.insert(0, HERE)

r = random.Random(7)
SM, FL = "\U0001F600", "\U0010FFFF"
WS = "\t\n\x0b\x0c\r \u00a0\u1680\u2000\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"
ALPH = ["ab", "ab" + SM, "a" + WS + "\u0085\u180e\u200b", "a\r\n", "aZ@[`{\x00\x7f\x80\u00df\u0130", SM + FL + "\uffff\ufffd\ue000"]


def text(n=None):
    return "".join(r.choice(r.choice(ALPH)) for _ in range(r.randrange(12) if n is None else n))


def hs(s):
    return '"' + "".join("\\x%X\\&" % ord(c) for c in s) + '"'


def fm(s):
    return '"' + "".join("\\u{%04X}" % ord(c) for c in s) + '"'


def fl(x):
    from gen import f
    return "(" + f(x) + ")"


T, R = [], []       # (what, haskell expression of [Int], firmiana expression of List Int)


def both(mod, name, args, res):
    """res: how the result becomes a list of Int; args: (haskell, firmiana) pairs"""
    h = "%s.%s %s" % (mod, name, " ".join(a for a, _ in args))
    f = "%s.%s %s" % (mod, name, " ".join(b for _, b in args))
    (T if mod == "Text" else R).append((name, "%s (%s)" % (res, h), "%s (%s)" % (res, f)))


def S(s):
    return hs(s), fm(s)


def I(n):
    return "(%d)" % n, "(%d)" % n


def F(x):
    return fl(x), fl(x)


def cases():
    texts = ["", "a", SM, WS, " a ", SM + "a" + SM] + [text() for _ in range(26)]
    for s in texts:
        both("Text", "units", [S(s)], "int")
        for name in ("splitWords", "splitLines"):
            both("Text", name, [S(s)], "strs")
        for name in ("reverseText", "trimBoth", "trimStart", "trimEnd"):
            both("Text", name, [S(s)], "str")
        both("Text", "codes", [S(s)], "ints")
        for name in ("upperAscii", "lowerAscii"):
            both("Text", name, [S(s)], "mstr")
        for _ in range(6):
            both("Text", "slice", [I(r.randrange(-9, 14)), I(r.randrange(-9, 14)), S(s)], "str")
        both("Text", "consCode", [I(ord(r.choice(SM + "a\x00" + FL))), S(s)], "str")
        i = r.randrange(len(s) + 1)
        for sub in ("", s[i:i + 1], s[i:i + 2], s[:2], s[-2:], text(1)):
            for name, res in (("split", "strs"), ("indexes", "ints"), ("contains", "bool"), ("startsWith", "bool"), ("endsWith", "bool")):
                both("Text", name, [S(sub), S(s)], res)
        for t in (s, s + "a", text(), s[:-1]):
            both("Text", "orderText", [S(s), S(t)], "int")
        pieces = [text(3) for _ in range(r.randrange(4))]
        both("Text", "join", [S(s), ("[" + ", ".join(map(hs, pieces)) + "]", "[" + ", ".join(map(fm, pieces)) + "]")], "str")
    for s in ["", "+", "-", "+5", "-0", "007", "12a", " 1", "9223372036854775807", "9223372036854775808", "-9223372036854775808", "-9223372036854775809", "18446744073709551617",
              "\u0661", "1" * 40, "0" * 40 + "9"] + ["%s%d" % (r.choice(["", "-", "+"]), r.getrandbits(r.choice([10, 63, 64, 65]))) for _ in range(20)]:
        both("Text", "toIntText", [S(s)], "mint")
    for c in list(range(0, 140)) + [0x130, 0x1F600]:
        both("Text", "upperCode", [I(c)], "mint")
        both("Text", "lowerCode", [I(c)], "mint")
    cs = [0, 97, 0xD7FF, 0xE000, 0xFFFF, 0x10000, 0x10FFFF]
    both("Text", "ofCodes", [(str(cs), str(cs))], "str")
    from gen import safe  # noqa: F401
    edge = [0.0, -0.0, 0.5, -0.5, 1.5, 2.5, -2.5, 0.49999999999999994, 5e-324, 4503599627370495.5, -4503599627370495.5, 4503599627370497.0, 9007199254740993.0, 9223372036854774784.0,
            9223372036854775808.0, -9223372036854775808.0, -9223372036854777856.0, 1e300, -1e300, 0.1, 0.3, 1.0]
    vals = [F(x) for x in edge + [r.uniform(-1e3, 1e3) for _ in range(10)] + [r.uniform(-2, 2) * 2.0 ** 63 for _ in range(6)]]
    vals += [("(0/0)", "(0/0)"), ("(1/0)", "(1/0)"), ("(-1/0)", "(-1/0)")]
    for a in vals:
        for name in ("roundI", "floorI", "ceilingI", "truncateI"):
            both("Real", name, [a], "int")
        for name in ("neg", "squareRoot"):
            both("Real", name, [a], "flt")
        for name in ("nanF", "infiniteF"):
            both("Real", name, [a], "bool")
        for b in r.sample(vals, 9) + vals[-3:] + [a]:
            for name in ("add", "sub", "mul", "divide"):
                both("Real", name, [a, b], "flt")
            for name in ("eqF", "ltF", "leF", "gtF", "geF"):
                both("Real", name, [a, b], "bool")
            both("Real", "compareF", [a, b], "int")
    for n in [0, 1, -1, 9007199254740993, -9007199254740993, 9223372036854775807, 4611686018427387905] + [r.getrandbits(63) for _ in range(9)]:
        both("Real", "ofInt", [I(n)], "flt")
    R.append(("piF", "flt Real.piF", "flt Real.piF"))
    R.append(("eF", "flt Real.eF", "flt Real.eF"))


HS = '''module Main where
import qualified Firmiana.Mono.Eval.Text as Text
import qualified Firmiana.Mono.Eval.Real as Real
int :: Int -> [Int]
int n = [n]
ints :: [Int] -> [Int]
ints = id
bool :: Bool -> [Int]
bool b = [if b then 1 else 0]
str :: String -> [Int]
str = map fromEnum
strs :: [String] -> [Int]
strs = concatMap (\\s -> -1 : str s)
mstr :: Maybe String -> [Int]
mstr = maybe [-2] str
mint :: Maybe Int -> [Int]
mint = maybe [-2] int
-- a Float as sign, scaled halves: exact
flt :: Double -> [Int]
flt x | isNaN x = [-3]
      | isInfinite x = [if x > 0 then -4 else -5]
      | otherwise = let (m, e) = decodeFloat (abs x) in [if x < 0 || isNegativeZero x then 1 else 0, fromInteger m, if x == 0 then 0 else e]
'''
FM = '''
int : Int -> List Int
int n =
    [ n ]


ints : List Int -> List Int
ints l =
    l


bool : Bool -> List Int
bool b =
    [ if b then
        1

      else
        0
    ]


str : String -> List Int
str s =
    List.map Char.toCode (String.toList s)


strs : List String -> List Int
strs l =
    List.concatMap (\\s -> -1 :: str s) l


mstr : Maybe String -> List Int
mstr m =
    Maybe.withDefault [ -2 ] (Maybe.map str m)


mint : Maybe Int -> List Int
mint m =
    Maybe.withDefault [ -2 ] (Maybe.map int m)


{-| the mantissa in [2^52, 2^53) and the exponent, as Haskell's decodeFloat gives them -}
flt : Float -> List Int
flt x =
    if isNaN x then
        [ -3 ]

    else if isInfinite x then
        [ if x > 0 then
            -4

          else
            -5
        ]

    else if x == 0 then
        [ if 1 / x < 0 then
            1

          else
            0
        , 0
        , 0
        ]

    else
        scale
            (if x < 0 then
                1

             else
                0
            )
            (abs x)
            0


scale : Int -> Float -> Int -> List Int
scale sign x e =
    if x >= 9007199254740992 then
        scale sign (x / 2) (e + 1)

    else if x < 4503599627370496 then
        scale sign (x * 2) (e - 1)

    else
        [ sign, truncate x, e ]
'''


def main():
    ap = argparse.ArgumentParser()
    for a in ("--elm", "--elm-home", "--work"):
        ap.add_argument(a, required=True)
    args = ap.parse_args()
    cases()
    d = os.path.join(args.work, "twins")
    shutil.rmtree(d, ignore_errors=True)
    for sub, src in (("hs/Firmiana/Mono/Eval", "compiler/src/Firmiana/Mono/Eval/%s.hs"), ("src/Compiler/Firmiana/Mono/Eval", "firmiana-tools/t5/kernel/Compiler/Firmiana/Mono/Eval/%s.fmn")):
        os.makedirs(os.path.join(d, sub))
        for m in ("Text", "Real"):
            shutil.copy(os.path.join(ROOT, src % m), os.path.join(d, sub))
    rows = T + R
    exported = set()
    for m in ("Text", "Real"):
        src = open(os.path.join(ROOT, "compiler/src/Firmiana/Mono/Eval/%s.hs" % m)).read()
        exported |= {ln.strip(" (,\n") for ln in src[src.index("("):src.index("  )\n")].splitlines() if ln.strip(" (,\n")}
    missing = exported - {n for n, _, _ in rows}
    chunks = [rows[i:i + 150] for i in range(0, len(rows), 150)]
    with open(os.path.join(d, "hs", "Main.hs"), "w") as f:
        f.write(HS)
        for i, c in enumerate(chunks):
            f.write("t%d :: [[Int]]\nt%d =\n  [ %s ]\n" % (i, i, "\n  , ".join(h for _, h, _ in c)))
        f.write("main :: IO ()\nmain = mapM_ print (concat [%s])\n" % ", ".join("t%d" % i for i in range(len(chunks))))
    with open(os.path.join(d, "src", "Main.fmn"), "w") as f:
        f.write("module Main exposing (main)\n\nimport Compiler.Firmiana.Mono.Eval.Real as Real\nimport Compiler.Firmiana.Mono.Eval.Text as Text\n\n" + FM)
        for i, c in enumerate(chunks):
            f.write("\n\nt%d : () -> List (List Int)\nt%d _ =\n    [ %s\n    ]\n" % (i, i, "\n    , ".join(x for _, _, x in c)))
        f.write("\n\nmain : Program () () ()\nmain =\n    Platform.worker\n        { init =\n            \\_ ->\n                let\n                    _ =\n                        List.foldl (\\row n -> n + List.length (Debug.log \"r\" row)) 0 (List.concat [ "
                + ", ".join("t%d ()" % i for i in range(len(chunks))) + " ])\n                in\n                ( (), Cmd.none )\n        , update = \\_ _ -> ( (), Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")
    json.dump(cterun.ELM_JSON, open(os.path.join(d, "elm.json"), "w"))
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}
    env.update(ELM_HOME=args.elm_home, FIRMIANA_NO_CTE="1")

    def sh(cmd):
        p = subprocess.run(["timeout", "280"] + cmd, cwd=d, env=env, capture_output=True, text=True)
        if p.returncode:
            sys.exit("FAIL %s\n%s" % (" ".join(cmd)[:200], (p.stdout + p.stderr)[-1500:]))
        return p.stdout
    h = [ln for ln in sh(["runghc", "--ghc-arg=-ihs", "--ghc-arg=-O0", "hs/Main.hs"]).splitlines()]
    sh([args.elm, "make", "src/Main.fmn", "--output=t.c"])
    sh(["gcc", "-std=c99", "-ffp-contract=off", "-w", "-O1", "t.c", "-o", "t", "-lm"])
    m = [ln[3:] for ln in sh(["./t"]).splitlines() if ln.startswith("r: ")]
    bad = 0
    if len(h) != len(rows) or len(m) != len(rows):
        sys.exit("FAIL lines: %d rows, Haskell %d, twin %d" % (len(rows), len(h), len(m)))
    for (name, a, b), x, y in zip(rows, h, m):
        if x != y:
            bad += 1
            if bad <= 12:
                print("DIFF %s\n   %s\n   Haskell %s\n   twin    %s" % (name, a[:200], x[:160], y[:160]))
    print("twins: %d functions (%s not covered), %d rows, %d differ" % (len(exported), ", ".join(sorted(missing)) or "none", len(rows), bad))
    sys.exit(1 if bad else 0)


main()
