"""RANGE-2: the number of elements of `a .. step .. b` at Int and Word64 (Iter.rangeByCounted: an unsigned 64 bit division written in
signed Int arithmetic), for random and edge values, against Python's integers. The program prints the size hint of each range (-1 for
`Nothing`: above maxInt elements) and its first two elements."""
import random

M, T = 2 ** 63, 2 ** 64


def count(a, b, s):
    if s == 0 or (s > 0 and a > b) or (s < 0 and a < b): return 0
    return abs(b - a) // abs(s) + 1


def cases(seed, signed, n):
    rnd = random.Random(seed)
    lo, hi = (-M, M - 1) if signed else (0, T - 1)
    edges = [lo, lo + 1, lo + 2, hi, hi - 1, hi - 2, 0, 1, 2, 3, 5, M - 1, M // 2, M // 3, 10 ** 9] + ([-1, -2, -3, -M // 2] if signed else [M, M + 1, M + 2, T // 3])
    def value():
        k = rnd.random()
        if k < 0.5: return rnd.choice(edges)
        if k < 0.7: return rnd.randint(lo, hi)
        v = rnd.getrandbits(rnd.randint(1, 64))
        if signed and rnd.random() < 0.5: v = -v
        return min(hi, max(lo, v))
    return [(value(), value(), value()) for _ in range(n)]


def literal(x):
    """an Int expression with the 64 bits of x"""
    x = x - T if x >= M else x
    return "(-9223372036854775807 - 1)" if x == -M else "(%d)" % x if x < 0 else str(x)


def program(n=400):
    """(source, expected output)"""
    ints, words = cases(1, True, n), cases(2, False, n)
    want = []
    for (a, b, s) in ints + words:
        c = count(a, b, s)
        first = [str(a + i * s) for i in range(min(2, c))]
        want.append("%s %s" % (c if c < M else -1, ",".join(first)))
    table = lambda l: "\n    , ".join("( %s, %s, %s )" % tuple(map(literal, c)) for c in l)
    source = """module StepCounts exposing (main)

import Iter exposing (Iter(..))
import Word64


line : (a -> String) -> Iter s a -> String
line f it =
    case it of
        Iter _ size _ ->
            String.fromInt (Maybe.withDefault -1 size) ++ " " ++ String.join "," (Iter.toList (Iter.map f (Iter.take 2 it)))


show : String -> String -> ()
show name value =
    let
        _ =
            Debug.log name value
    in
    ()


ints : List ( Int, Int, Int )
ints =
    [ %s
    ]


words : List ( Int, Int, Int )
words =
    [ %s
    ]


results : List ()
results =
    List.foldl (\\( a, b, s ) _ -> [ show "Int" (line String.fromInt (a .. s .. b)) ]) [] ints
        ++ List.foldl (\\( a, b, s ) _ -> [ show "Word64" (line Word64.toString (Word64.fromInt a .. Word64.fromInt s .. Word64.fromInt b)) ]) [] words


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( List.foldl (\\_ m -> m) () results, Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
""" % (table(ints), table(words))
    return source, "".join('%s: "%s"\n' % ("Int" if i < n else "Word64", w) for i, w in enumerate(want))
