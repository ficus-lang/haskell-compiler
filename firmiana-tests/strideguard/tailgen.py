"""tailgen.py -- random plain tail loops for run.py: the element types, values and updates of firmiana-tests/range3r/gen.py (counted and uncounted
elements, early exits, shared and unique vectors, one vector twice, the vector under an own name) in loops written as tail calls, with
indices (a * i + c) >> k, steps as literals and parameters, up and down, the exit test written either way."""
import importlib.util, os

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("range3r_gen", os.path.join(HERE, "..", "range3r", "gen.py"))
base = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(base)
Base = base.G


class G(Base):
    def idx(self, ix):
        k = self.r.random()
        if k < 0.35: return Base.idx(self, ix)
        if k < 0.55: return "(%s + c)" % ix
        if k < 0.75: return "(%d * %s + %s)" % (self.ch(1, 2, 8), ix, self.ch("c", "1", "c + 1"))
        return "(Bitwise64.shiftRightBy %d (%d * %s + c))" % (self.ch(1, 3), self.ch(1, 2, 8), ix)

    def func(self, n):
        t, u = self.r.choice(list(base.ELEMS)), self.r.choice(list(base.ELEMS))
        if self.r.random() < 0.4: u = t
        up = self.r.random() < 0.65
        step, given = (self.ch("1", "1", "2", "s", "s", "s") if up else self.ch("1", "1", "2")), self.ch(1, 2, 3)
        test = self.ch("i >= end", "end <= i") if up else self.ch("i < end", "end > i")
        nxt = "(i %s %s)" % ("+" if up else "-", step)
        shape = self.ch("read", "write", "write", "write", "while", "pair")
        vs = [("v1", u)]
        own = vs + [("w", t)]
        sig = "go%d : Int -> Int -> Int -> Int -> Int -> Vector (%s) -> Vector (%s) -> " % (n, t, u)
        head = "go%d extra i end s c w v1 %%s=\n    if %s then\n        %%s\n\n    " % (n, test)
        call = "go%d extra %s end s c %%s v1" % (n, nxt)
        start = "go%d extra %s %d (modBy 4 extra) v0 v1" % (n, "lo (hi + 1)" if up else "hi lo", given)
        if self.r.random() < 0.15: start = "go%d extra %s %d (modBy 4 extra - 1) v0 v1" % (n, "lo (hi + 1)" if up else "hi lo", given)
        wsig = "f%d : Int -> Int -> Int -> Vector (%s) -> Vector (%s) -> " % (n, t, u)
        whead = "f%d extra lo hi v0 v1 =\n    " % n
        if shape == "read":
            e = " + ".join("(%s)" % self.num(q, self.get(q, "i", v)) for v, q in [("w", t), ("v1", u)][: self.ch(1, 2)])
            text = sig + "Int -> Int\n" + head % ("acc ", "acc") + "else\n        " + call % "w" + " (modBy 100003 (acc * 31 + %s))\n" % e
            return text + "\n\n" + wsig + "Int\n" + whead + start + " 0\n", "Int", 1, t, u, "n"
        if shape == "pair":
            text = sig + "Int -> ( Int, Vector (%s) )\n" % t + head % ("acc ", "( acc, w )") + "else\n        " + call % ("(%s)" % self.upd(t, "i", "w", own)) + " (modBy 100003 (acc * 7 + %s))\n" % ("(%s)" % self.num(t, self.get(t, "i", "w")))
            return text + "\n\n" + wsig + "( Int, Vector (%s) )\n" % t + whead + start + " 0\n", "Int", 1, t, u, "p"
        text = sig + "Vector (%s)\n" % t + head % ("", "w")
        if shape == "while": text += "else if %s > extra * 9 then\n        %s\n\n    " % ("(%s)" % self.num(t, self.get(t, "i", "w")), self.ch("w", self.upd(t, "i", "w", own)))
        text += "else\n        " + call % ("(%s)" % self.upd(t, "i", "w", own)) + "\n"
        return text + "\n\n" + wsig + "Vector (%s)\n" % t + whead + start + "\n", "Int", 1, t, u, "v"


def program(seed, loops=7):
    base.G = G
    try: src = base.program(seed, loops)
    finally: base.G = Base
    return src.replace("import Iter\nimport Step\n", "import Bitwise64\n", 1)


if __name__ == "__main__":
    import sys
    sys.path.insert(0, os.path.join(HERE, "..", "range3r")); print(program(int(sys.argv[1])))
