"""bounds.py -- PT-1: the boundary of every term of the condition, on both sides, against a model in Python.

One loop for each a in {1, 8, 64}, k in {0, 6, 50}, up and down, reading or writing (docs/notes/PT-1.md), up with the step as a parameter, and
loops with literal steps, ends and offsets. (k = 50: only there can an index be in range with an end of 2^56 or an offset of 2^61.) `fuel` ends
each loop after a few turns, so that a step of 0 or a far end is no endless loop. The model runs the program's own loop with wrapping
Int and Vector.get as Elm has them, and separately says for which calls the condition holds; nothing here comes from the compiler."""
import random, re

M = 2 ** 64
FUEL = 9


def wrap(n): return (n + 2 ** 63) % M - 2 ** 63


class Loop:
    """up: x >= e ends it, x + s; down: x < e ends it, x - s. s, e, c: None = a parameter, else a literal; c2: the offset is 2 * c - d"""
    def __init__(self, name, a, k, up, write, s=None, e=None, c=None, two=False):
        self.name, self.a, self.k, self.up, self.write, self.s, self.e, self.c, self.two = name, a, k, up, write, s, e, c, two
        if not up and s is None: self.s = 1

    def text(self):
        x = "x" if self.a == 1 else "%d * x" % self.a
        c = str(self.c) if self.c is not None else "2 * c - d" if self.two else "c"
        ix = x if self.c == 0 else "%s + %s" % (x, c)
        if self.k: ix = "Bitwise64.shiftRightBy %d (%s)" % (self.k, ix)
        e, s = "e" if self.e is None else str(self.e), "s" if self.s is None else str(self.s)
        after = "w" if self.write else "acc"
        turn = ("%s (x %s %s) e s c d (fuel - 1) (Vector.update (%s) (\\old -> 3 * old + x) w) acc" if self.write else
                "%s (x %s %s) e s c d (fuel - 1) w (31 * acc + at (%s) w)") % (self.name, "+" if self.up else "-", s, ix)
        ty = "Int -> Int -> Int -> Int -> Int -> Int -> Vector Int -> Int -> " + ("Vector Int" if self.write else "Int")
        return "%s : %s\n%s x e s c d fuel w acc =\n    if x %s %s then\n        %s\n\n    else if fuel <= 0 then\n        %s\n\n    else\n        %s\n" % (
            self.name, ty, self.name, ">=" if self.up else "<", e, after, after, turn)

    def values(self, x, e, s, c, d):
        return (x, e if self.e is None else self.e, s if self.s is None else self.s, self.c if self.c is not None else wrap(2 * c - d) if self.two else c)

    def fast(self, x, e, s, c, d, n):
        x, e, s, c = self.values(x, e, s, c, d)
        if not 0 <= c <= 2 ** 61: return False
        if self.up: return x >= 0 and x < e <= 2 ** 56 and (self.s is not None or 0 < s <= 2 ** 62) and (self.a * (e - 1) + c) >> self.k < n
        return 0 <= e <= x <= 2 ** 56 and (self.a * x + c) >> self.k < n

    def run(self, x, e, s, c, d, n):
        x, e, s, c = self.values(x, e, s, c, d)
        v, acc, fuel = [q * 7 + 1 for q in range(n)], 0, FUEL
        while not (x >= e if self.up else x < e) and fuel > 0:
            i = wrap(self.a * x + c) >> self.k
            if self.write:
                if 0 <= i < n: v[i] = wrap(3 * v[i] + x)
            else: acc = wrap(31 * acc + (v[i] if 0 <= i < n else -5))
            x, fuel = wrap(x + s if self.up else x - s), fuel - 1
        if self.write:
            for q in v: acc = wrap(31 * acc + q)
        return acc


def loops():
    out = []
    for up in (True, False):
        for a in (1, 8, 64):
            for k in (0, 6, 50):
                out.append(Loop("%s%dk%d" % ("up" if up else "down", a, k), a, k, up, (a + k) % 4 != 0 if up else (a + k) % 4 == 0))
    out += [Loop("upTwo", 8, 6, True, False, two=True), Loop("downTwo", 8, 6, False, True, two=True),
            Loop("upLitStep", 3, 0, True, True, s=2), Loop("upLitAll", 8, 3, True, False, s=3, e=9, c=5), Loop("downLitAll", 8, 3, False, False, s=2, e=0, c=5),
            Loop("downNoOffset", 1, 0, False, True, s=1, e=0, c=0), Loop("upBigStep", 1, 0, True, False, s=2 ** 61, c=0), Loop("downBigStep", 1, 0, False, False, s=2 ** 61, c=0),
            Loop("downEndBelow", 1, 0, False, False, s=1, e=-2, c=0)]
    return out


EDGE = [-2 ** 63, -2 ** 62, -2 ** 58, -2, -1, 0, 1, 2 ** 55, 2 ** 56 - 1, 2 ** 56, 2 ** 56 + 1, 2 ** 57, 2 ** 58, 2 ** 58 + 1, 2 ** 61 - 1, 2 ** 61, 2 ** 61 + 1, 2 ** 62, 2 ** 62 + 1, 2 ** 63 - 1]


def calls(l, rnd):
    """(x, e, s, c, d, n): around a call for which every term just holds, one term at a time; then values drawn from the edges"""
    got, a, k = [], l.a, l.k
    far = lambda top, c: (a * top + c) >> k       # the greatest index
    put = lambda *t: got.append(t)
    for c in (0, 3, a, 2 ** 6, 2 ** 6 - 1):
        for lo, top in ((0, 3), (2, 6), (5, 5)):
            for n in (far(top, c), far(top, c) + 1, far(top, c) + 2):                             # the length
                if l.up: put(lo, top + 1, 1, c, c, n)
                else: put(top, lo, 1, c, c, n)
    n = far(7, 64) + 1
    for d in (-2, -1, 0, 1):                                                                       # x >= 0, x < e, e >= 0, x >= e
        for c in (0, a, 2 * a, 64):
            if l.up: put(d, 5, 1, c, c, n); put(5 + d, 5, 1, c, c, n)
            else: put(4, d, 1, c, c, n); put(3 + d, 3, 1, c, c, n)
    for c in (-65, -64, -a, -1): put(*((1, 5, 1, c, c, n) if l.up else (5, 1, 1, c, c, n)))        # c >= 0
    for s in (-2 ** 63, -2 ** 62, -1, 0, 1, 2, 2 ** 62 - 1, 2 ** 62, 2 ** 62 + 1, 2 ** 63 - 1):      # the step
        if l.up: put(1, 6, s, 0, 0, n); put(3, 6, s, 1, 1, n)
    if k == 50:                                                                                    # 2^56, 2^61: an index in range
        for t in (2 ** 56 - 1, 2 ** 56, 2 ** 56 + 1):
            for c in (0, 5):
                for more in (0, 1): put(*((t - 3, t, 1, c, c, far(t - 1, c) + more) if l.up else (t, t - 3, 1, c, c, far(t, c) + more)))
        for c in (2 ** 61 - 1, 2 ** 61, 2 ** 61 + 1):
            for more in (0, 1): put(*((0, 4, 1, c, c, far(3, c) + more) if l.up else (3, 0, 1, c, c, far(3, c) + more)))
    for big in (2 ** 57, 2 ** 58, 2 ** 58 + 1, 2 ** 60, 2 ** 62, 2 ** 63 - 1):                       # a * (e - 1) + c would wrap
        for c in (0, a, 2 ** 6): put(*((0, big, 1, c, c, n) if l.up else (big, 0, 1, c, c, n)))
    for c in (2 ** 62, 2 ** 63 - 1, 2 ** 63 - 8): put(*((1, 5, 1, c, c, n) if l.up else (5, 1, 1, c, c, n)))
    for _ in range(12):
        pick = lambda q, p: rnd.choice(EDGE) if rnd.random() < p else q
        lo, top, c = rnd.randint(0, 5), rnd.randint(0, 9), rnd.randint(0, 80)
        x, e = (lo, top) if l.up else (top, lo)
        put(pick(x, .3), pick(e, .3), pick(rnd.randint(1, 4), .3), pick(c, .3), pick(rnd.randint(0, 80), .3), rnd.randint(0, max(1, far(9, 80))))
    return list(dict.fromkeys(t for t in got if 0 <= t[5] <= 7000))


def program(seed=1):
    """(source, the lines it must print, the number of calls for which the condition holds)"""
    rnd, src, lines, taken, rows = random.Random(seed), [], [], 0, []
    lit = lambda n: "least" if n == -2 ** 63 else "(%d)" % n if n < 0 else str(n)
    for l in loops():
        cs = calls(l, rnd)
        src.append(l.text())
        arg = "%s x e s c d %d (vec n) 0" % (l.name, FUEL)
        src.append("%sRow : Row -> Int\n%sRow ( ( x, e ), ( s, c ), ( d, n ) ) =\n    %s\n" % (l.name, l.name, "hash (%s)" % arg if l.write else arg))
        for i in range(0, len(cs), 25):
            part = cs[i:i + 25]
            rows.append("show \"%s %d\" (List.map %sRow [ %s ])" % (l.name, i, l.name, ", ".join("( ( %s, %s ), ( %s, %s ), ( %s, %s ) )" % tuple(map(lit, t)) for t in part)))
            lines.append("%s %d: [%s]" % (l.name, i, ",".join(str(l.run(*t)) for t in part)))
            taken += sum(l.fast(*t) for t in part)
    text = """module Main exposing (main)

import Bitwise64
import Vector exposing (Vector)


type alias Row =
    ( ( Int, Int ), ( Int, Int ), ( Int, Int ) )


least : Int
least =
    -9223372036854775807 - 1


vec : Int -> Vector Int
vec n =
    Vector.initialize n (\\q -> q * 7 + 1)


at : Int -> Vector Int -> Int
at i v =
    case Vector.get i v of
        Just found ->
            found

        Nothing ->
            -5


hash : Vector Int -> Int
hash v =
    List.foldl (\\q acc -> 31 * acc + q) 0 (Vector.toList v)


""" + "\n\n".join(src) + "\n\nreport : () -> List ()\nreport _ =\n    [ " + "\n    , ".join(rows) + "\n    ]\n\n\n"
    import run
    return text + run.MAIN % "(report ())", lines, taken


# the terms of the condition, by what they say (`term`): the switch SG_DROP=NAME leaves that term out of every condition
TERMS = ["x>=0", "x<end", "end<=2^56", "s>0", "s<=2^62", "c>=0", "c<=2^61", "last<len", "end>=0", "x>=end", "x<=2^56"]


def term(t, nth, up):
    # GG-1 (Firmiana.Mono.QueryBound): the facts of a claim (0 <= a, 2^56 >= a) and its bound tests (len > sup), by their text
    if t.startswith("0 <= "): return "a>=0"
    if t.startswith("INT64_C(72057594037927936) >= "): return "a<=2^56"
    if t.startswith("FMN_VECTOR_LEN("): return "sup<len"
    # VEC-LOOP (Firmiana.Mono.VecLoop): a counter by 0 or 1 (g + (end - x) <= len, its bounds), a follower (f >= 0, f <= x), by their text
    if "FMN_VECTOR_LEN" in t and " + (" in t: return "g+n<=len"
    if "FMN_VECTOR_LEN" in t: return "last<len"
    if up and nth >= 3 and re.fullmatch(r"v_\w+ <= v_\w+", t): return "f<=x"
    if up and nth >= 3 and re.fullmatch(r"v_\w+ >= 0", t): return "f>=0"
    if up and nth >= 3 and re.fullmatch(r"v_\w+ <= INT64_C\(72057594037927936\)", t): return "g<=2^56"
    if t.startswith("rg_c"): return "c>=0" if ">=" in t else "c<=2^61"
    if up: return ["x>=0", "x<end", "end<=2^56", "s>0", "s<=2^62"][nth]
    return ["end>=0", "x>=end", "x<=2^56"][nth]


if __name__ == "__main__": print(program()[0])
