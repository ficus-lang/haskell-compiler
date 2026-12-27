#!/usr/bin/env python3
"""gen.py -- H22-3 review: writes cases/G1Text.fmn (String kernels on awkward texts) and cases/G2Float.fmn (Float kernels at the
limits and on random bit patterns). Fixed seeds: the files are kept in the tree. gen.py DIR SEED writes others."""
import os, random, struct, sys

HERE = sys.argv[1] if __name__ == "__main__" and len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "cases")
SEED = int(sys.argv[2]) if __name__ == "__main__" and len(sys.argv) > 2 else 0


def main_of(names):
    logs = "".join("                    _ =\n                        Debug.log \"%s\" %s\n\n" % (n, n) for n in names)
    return ("main : Program () () ()\nmain =\n    Platform.worker\n        { init =\n            \\_ ->\n                let\n" + logs.rstrip("\n")
            + "\n                in\n                ( (), Cmd.none )\n        , update = \\_ _ -> ( (), Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")


def lit(s):
    return '"' + "".join(c if c.isalnum() and ord(c) < 128 or c in " ,.+-" else "\\u{%04X}" % ord(c) for c in s) + '"'


def text():
    r = random.Random(SEED + 1)
    smile, flag = "\U0001F600", "\U0010FFFF"
    fixed = ["", "a", smile, "a" + smile + "b", smile + smile, "e\u0301" + smile, flag + "\uFFFD" + "\uFFFF", "\x00a\x00", "??=\\\"\n", "\u00DF\u0130"]
    ws = "\t\n\x0b\x0c\r \u00a0\u1680\u2000\u2005\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"
    notws = "\u0085\u180e\u200b\u200c\u2060\x1c\x1f\x08\x0e"
    out = ["module Main exposing (main)\n\n-- written by gen.py: the String kernels on texts with surrogate pairs, NUL, every white space code point and look-alikes\n"]
    names = []

    def value(name, ty, body):
        names.append(name)
        out.append("\n%s : %s\n%s =\n    %s\n" % (name, ty, name, body))
    helpers = '''
codes : String -> List Int
codes s =
    List.map Char.toCode (String.toList s)


allSlices : String -> List ( List Int, Int )
allSlices s =
    List.concatMap (\\a -> List.map (\\b -> ( codes (String.slice a b s), String.length (String.slice a b s) )) (List.range -7 7)) (List.range -7 7)


cuts : String -> List (List Int)
cuts s =
    List.concatMap (\\n -> List.map codes [ String.left n s, String.right n s, String.dropLeft n s, String.dropRight n s ]) (List.range -2 6)


parts : String -> List (List (List Int))
parts s =
    List.map (List.map codes) [ String.words s, String.lines s, [ String.trim s, String.trimLeft s, String.trimRight s, String.reverse s ], String.split "" s ]


search : String -> String -> ( List Int, List (List Int), List Bool )
search sub s =
    ( String.indexes sub s ++ String.indices sub s, List.map codes (String.split sub s), [ String.contains sub s, String.startsWith sub s, String.endsWith sub s ] )


firsts : String -> List ( Int, List Int, Int )
firsts s =
    case String.uncons s of
        Just ( c, rest ) ->
            ( Char.toCode c, codes rest, String.length rest ) :: firsts rest

        Nothing ->
            []

'''
    out.append(helpers)
    for i, s in enumerate(fixed[:7]):
        value("slices%d" % i, "List ( List Int, Int )", "allSlices " + lit(s))
    for i, s in enumerate(fixed):
        value("cuts%d" % i, "List (List Int)", "cuts " + lit(s))
        value("firsts%d" % i, "List ( Int, List Int, Int )", "firsts " + lit(s))
    spaced = [ws, ws + "x" + ws, notws, notws + " x " + notws, "a\r\nb\rc\nd\n\re\r\n", "\r", "\n", "\r\n\r\n", " ", "x" + ws + "y" + notws + "z", "a\u2028b\u2029c"]
    for _ in range(6):
        spaced.append("".join(r.choice(ws + notws + "ab" + smile) for _ in range(14)))
    for i, s in enumerate(spaced + fixed):
        value("parts%d" % i, "List (List (List Int))", "parts " + lit(s))
    pairs = [("aa", "aaaaa"), ("aba", "ababababa"), (smile, "x" + smile + smile + "y" + smile), ("", "a" + smile), ("", ""), ("a", ""), ("ab", "a"), ("\x00", "\x00a\x00"), (smile + "b", fixed[3]), ("\u00e9", "\u00c3\u00a9\u00e9"), ("b\r\n", "ab\r\nb\r\n")]
    for _ in range(8):
        pairs.append(("".join(r.choice("ab" + smile) for _ in range(r.choice([1, 2, 2]))), "".join(r.choice("ab" + smile) for _ in range(16))))
    for i, (a, b) in enumerate(pairs):
        value("search%d" % i, "( List Int, List (List Int), List Bool )", "search %s %s" % (lit(a), lit(b)))
    ints = ["", "+", "-", "+0", "-0", "00012", "+7", "--1", "+-1", "1 ", " 1", "1.0", "0x10", "1e3", "9223372036854775807", "9223372036854775808", "-9223372036854775808",
            "-9223372036854775809", "+9223372036854775807", "+9223372036854775808", "18446744073709551616", "18446744073709551617", "000000000000000000000000000009223372036854775807",
            "99999999999999999999999999999", "\u0661\u0662", "\uff11", "1\x00", "9223372036854775800", "-9223372036854775800"]
    value("toInts", "List (Maybe Int)", "List.map String.toInt [ " + ", ".join(lit(s) for s in ints) + " ]")
    value("fromInts", "List String", "List.map String.fromInt [ 0, -0, -1, 9223372036854775807, -9223372036854775807 - 1, 1000000 ]")
    value("froms", "List (List Int)", "List.map codes [ String.fromList (List.map Char.fromCode [ 0, 55296, 57343, 55295, 57344, 65535, 65536, 1114111, 1114112, -1, 97 ]), "
          "String.cons (Char.fromCode 56320) \"b\", String.fromList [], String.concat [ \"a\", \"\", \"\\u{1F600}\" ], String.join \"\\u{1F600}\" [ \"\", \"\", \"x\" ], String.join \"q\" [], String.repeat 3 \"\\u{1F600}a\", "
          "String.padLeft 5 '\\u{1F600}' \"a\", String.padRight 5 'x' \"\\u{1F600}\", String.replace \"\\u{1F600}\" \"-\" \"a\\u{1F600}\\u{1F600}b\" ]")
    value("lengths", "List Int", "List.map String.length [ " + ", ".join(lit(s) for s in fixed) + " ]")
    value("cases", "List String", "[ String.toUpper \"@az[`{\\u{0000}\\u{007F}\", String.toLower \"@AZ[`{\", String.fromChar (Char.toUpper 'z'), String.fromChar (Char.toLower 'Z') ]")
    value("upperSharp", "List String", "[ String.toUpper \"stra\\u{00DF}e\", String.toUpper \"\\u{00FF}\\u{0149}\" ]")
    value("lowerSigma", "List String", "[ String.toLower \"\\u{039F}\\u{03A3}\", String.toLower \"\\u{0130}\" ]")
    value("chars", "List Int", "List.map Char.toCode [ Char.toUpper '\\u{00FF}', Char.toLower '\\u{0130}', Char.toLocaleUpper '\\u{00DF}', Char.toLocaleUpper 'a', Char.toLocaleLower 'A' ]")
    value("order", "List Order", "[ compare \"\\u{FFFF}\" \"\\u{10000}\", compare \"a\" \"a\\u{0000}\", compare \"\" \"a\", compare \"Z\" \"a\", compare \"\\u{00E9}\" \"z\", compare [ \"b\" ] [ \"a\", \"c\" ] ]")
    value("folds", "( List Int, List Int, List Int )", "( String.foldl (\\c acc -> Char.toCode c :: acc) [] \"a\\u{1F600}b\", String.foldr (\\c acc -> Char.toCode c :: acc) [] \"a\\u{1F600}b\", codes (String.map (\\c -> if c == 'a' then '\\u{1F600}' else 'z') \"ab\\u{1F600}a\") )")
    value("filters", "( List Int, List Bool )", "( codes (String.filter (\\c -> c /= '\\u{1F600}') \"a\\u{1F600}b\"), [ String.any Char.isDigit \"\", String.all Char.isDigit \"\", String.any ((==) '\\u{1F600}') \"a\\u{1F600}\", String.all ((/=) '\\u{0000}') \"a\\u{0000}\" ] )")
    open(os.path.join(HERE, "G1Text.fmn"), "w").write("".join(out) + "\n\n" + main_of(names))


def f(x):
    if x == 0:
        return "-0.0" if struct.pack(">d", x)[0] else "0.0"
    t = repr(x)
    if "e" in t:
        m, e = t.split("e")
        t = (m if "." in m else m + ".0") + "e" + str(int(e))
    return t


def floats():
    r = random.Random(SEED + 2)
    edge = [0.0, -0.0, 0.5, -0.5, 1.5, -1.5, 2.5, -2.5, 0.49999999999999994, -0.49999999999999994, 1e-300, 5e-324, -5e-324, 2.2250738585072014e-308, 4503599627370495.5, -4503599627370495.5, 4503599627370496.0,
            4503599627370497.0, 9007199254740991.0, -9007199254740993.0, 9223372036854774784.0, 9223372036854775808.0, -9223372036854775808.0, -9223372036854777856.0, 1e19, -1e19,
            1.7976931348623157e308, -1.7976931348623157e308, 2147483647.5, -2147483648.5, 0.1, 0.2, 0.3, 1e21, 1e-7, 123456789012345680000.0, 1e23, 9.5, 8388607.5]
    rnd = []
    while len(rnd) < 40:
        x = struct.unpack(">d", struct.pack(">Q", r.getrandbits(64)))[0]
        if x == x and abs(x) != float("inf"):
            rnd.append(x)
    rnd += [r.uniform(-1e6, 1e6) for _ in range(30)] + [r.uniform(-1, 1) * 2.0 ** 63 for _ in range(10)] + [r.randrange(-10 ** 6, 10 ** 6) + 0.5 for _ in range(10)]
    allf = edge + rnd
    out = ["module Main exposing (main)\n\n-- written by gen.py: the exact Float kernels; `bits` shows the sign of a zero and is computed at run time from the static data\n\nimport Vector exposing (Vector)\n"]
    names = []

    def value(name, ty, body, log=None):
        names.append(log or name)
        out.append("\n\n%s : %s\n%s =\n    %s\n" % (name, ty, name, body))
    out.append('''

sign : Float -> ( Float, Bool )
sign x =
    ( x, 1 / x < 0 )
''')
    chunk = [allf[i:i + 20] for i in range(0, len(allf), 20)]
    for i, xs in enumerate(chunk):
        l = "[ " + ", ".join(f(x) for x in xs) + " ]"
        value("ints%d" % i, "List ( List Int, List Bool )", "List.map (\\x -> ( [ round x, floor x, ceiling x, truncate x ], [ isNaN x, isInfinite x ] )) " + l)
        value("vals%d" % i, "List Float", l, "(List.map sign vals%d)" % i)
        ys = xs[1:] + xs[:1]
        for op, nm in (("+", "add"), ("-", "sub"), ("*", "mul")):
            value("%s%d" % (nm, i), "List Float", "[ " + ", ".join("%s %s %s" % (f(a), op, f(b)) for a, b in zip(xs, ys) if abs(eval("a %s b" % op)) != float("inf")) + " ]", "(List.map sign %s%d)" % (nm, i))
        value("div%d" % i, "Vector Float", "Vector.fromList [ " + ", ".join("%s / %s" % (f(a), f(b)) for a, b in zip(xs, ys) if b != 0 and safe(a, b)) + " ]", "(List.map sign (Vector.toList div%d))" % i)
        value("root%d" % i, "List Float", "[ " + ", ".join("sqrt %s" % f(abs(a) if a != 0 else a) for a in xs) + " ]", "(List.map sign root%d)" % i)
        value("neg%d" % i, "List Float", "List.map (\\x -> 0 - negate x) (List.map negate %s)" % l, "(List.map sign neg%d)" % i)
    big = [0, 1, -1, 9007199254740993, -9007199254740993, 9223372036854775807, 9223372036854775296, 4611686018427387905, 1152921504606846977] + [r.getrandbits(63) - 2 ** 62 for _ in range(20)]
    value("ofInts", "List Float", "List.map toFloat [ " + ", ".join(map(str, big)) + ", -9223372036854775807 - 1 ]")
    value("overflow", "List Int", "[ round (1.0e308 * 10), round (-1.0e308 * 10), truncate (1.0e308 * 10 - 1.0e308 * 10), floor (toFloat 9223372036854775807), ceiling 0.1, ceiling -0.9 ]")
    value("consts", "List Float", "[ pi, e, pi * 2, degrees 180, turns 1, radians 1, abs -0.0, abs -2.5, 7 - e ]", "(List.map sign consts)")
    value("lossy", "List Bool", "[ 0.1 + 0.2 == 0.3, 1.0e16 + 1 == 1.0e16, 5.0e-324 / 2 == 0, 9007199254740993 == 9007199254740992.0, 0.1 * 3 > 0.3 ]")
    body = "".join(out)
    logs = "".join("                    _ =\n                        Debug.log \"%s\" %s\n\n" % (n.strip("()").split()[-1].strip("()"), n) for n in names)
    m = main_of([])
    m = m.replace("                let\n", "                let\n" + logs.rstrip("\n") + "\n")
    open(os.path.join(HERE, "G2Float.fmn"), "w").write(body + "\n\n" + m)


def safe(a, b):
    try:
        return abs(a / b) != float("inf")
    except OverflowError:
        return False


if __name__ == "__main__":
    os.makedirs(HERE, exist_ok=True)
    text()
    floats()
