#!/usr/bin/env python3
"""The flags of fmnflags.py are those of the compiler's sources, and the harness compiles Firmiana's C with them.
python3 -B bench/harness/test_fmnflags.py"""
import os, re, sys, tempfile, unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import compileset, fmnflags, gate, layouts


def source(root, name):
    path = os.path.join(root, "terminal", "src", name)
    if not os.path.exists(path):
        return None
    with open(path) as f:
        return f.read()


def body(text, name):
    """the indented lines that define NAME"""
    m = re.search(r"^%s(?: \w+)* =\n((?:[ \t]+.*\n)+)" % name, text, re.M)
    if not m:
        raise AssertionError("no definition of %s: test_fmnflags.py must learn the compiler's new form" % name)
    return m[1]


def words(expr, cc_flags):
    """the flags of a list such as ["-O2", noStrictAliasing]; a name is a definition of CcFlags.hs"""
    res = []
    for lit, name in re.findall(r'"([^"]*)"|(?:CcFlags\.)?\b([a-z]\w*)', expr):
        res += [lit] if lit else words(body(cc_flags, name), cc_flags)
    return res


def compiler_flags(root):
    """(optimized, development) of the compiler whose sources are under `root`"""
    native, cc_flags = source(root, "Native.hs"), source(root, "CcFlags.hs")
    m = re.fullmatch(r"\s*(\[[^\]]*\]) \+\+ \(if debug then \[[^\]]*\] else (.*)\)\s*", body(native, "ccFlags"))
    if not m:
        raise AssertionError("ccFlags has a new form: test_fmnflags.py must learn it")
    return words(m[1], cc_flags) + words(m[2], cc_flags), words(body(native, "devCcFlags"), cc_flags)


class Sources(unittest.TestCase):
    def test_optimized(self):
        ours = fmnflags.STD + fmnflags.FP + fmnflags.OPTIMIZED
        self.assertIn(fmnflags.NO_ALIAS, ours)     # in the harness with or without the merge
        if source(REPO, "CcFlags.hs") is None:
            print("NOTE test_fmnflags: no terminal/src/CcFlags.hs (before the ALIAS-1 merge); the only allowed difference is "
                  "%s, which the harness has and this compiler does not" % fmnflags.NO_ALIAS, file=sys.stderr)
            ours = [w for w in ours if w != fmnflags.NO_ALIAS]
        self.assertEqual(compiler_flags(REPO)[0], ours)

    def test_development(self):
        self.assertEqual(compiler_flags(REPO)[1], fmnflags.STD + fmnflags.FP + fmnflags.DEV)

    def test_popcnt(self):
        self.assertEqual(re.findall(r'then \["([^"]*)"\] else \[\]', source(REPO, "NativePopcnt.hs")), [fmnflags.POPCNT])
        self.assertEqual(fmnflags.popcnt("tcc"), [])


class Users(unittest.TestCase):
    def test_compileset(self):
        head = compileset.CC_STD + [w for w in compileset.CC_FLAGS if w != "-w"]
        for m in compileset.MODES:
            got = head + [w.replace("{opt}", "-O2") for w in m["flags"]]
            want = (fmnflags.STD + fmnflags.FP + fmnflags.DEV if m["name"] == "dev"
                    else fmnflags.optimized(m["cc"]))
            self.assertEqual(got, want, m["name"])

    def test_one_file_row(self):
        for case in compileset.CASES.values():
            if "one_file" in case:
                mode = next(m for m in compileset.MODES if m["name"] == case["one_file"][0])
                self.assertIn(fmnflags.NO_ALIAS, mode["flags"])

    def test_layouts(self):
        self.assertEqual(layouts.FIRMIANA_FLAGS, fmnflags.optimized("gcc") + ["-w"])

    def test_gate(self):
        ran = []
        with tempfile.TemporaryDirectory() as out, mock.patch.object(gate, "capped", lambda cmd, *a: ran.append(cmd)):
            gate.build("gourdon", "countprimes", "fmn", out)
        cc = ran[1]
        self.assertEqual(cc[:cc.index("-o") - 1], ["gcc"] + fmnflags.optimized("gcc"))


if __name__ == "__main__":
    unittest.main()
