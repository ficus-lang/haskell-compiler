#!/usr/bin/env python3
"""Tests of the sets final-* of benchtime.txt (finalsets.py): python3 -B bench/harness/test_finalsets.py

Nothing is built. Two checks use the workspace and are skipped without it: the reference programs (bench/ref) and the
medians of earlier runs (bench/results)."""
import inspect, os, re, sys, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BENCH = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(BENCH, "morphic"))
sys.dont_write_bytecode = True
import binguard
import compileset
import corpusjs
import finalsets as F
import gate
import roc

SETS = F.read()
REF = os.path.join(F.WORK, "bench", "ref")
RESULTS = os.path.join(F.WORK, "bench", "results")


def rows_of(name):
    """[(row, layouts, runs, timeout)] of a section as the file has it"""
    return [(r, o.get("layouts", 1), o["runs"], o.get("timeout")) for word, o, _ in SETS[name] for r in F.expand(word)]


FINAL = {name: rows_of(name) for name in F.FINAL}
ROWS = [r[0] for name in F.FINAL for r in FINAL[name]]


class Sets(unittest.TestCase):
    def test_no_row_twice(self):
        self.assertEqual(sorted(r for r in set(ROWS) if ROWS.count(r) > 1), [])

    def test_the_union_is_the_rows_of_the_sources(self):
        want = {r for s in F.SOURCES for word, _, _ in SETS[s] for r in F.expand(word)}
        want |= {"count-1e17-plan-firmiana@1"}
        self.assertEqual(sorted(want - set(ROWS)), [])
        self.assertEqual(sorted(set(ROWS) - want), [])
        self.assertNotIn("morphic-rbtree-noreusecall-firmiana", ROWS)

    def test_rows_only_in_the_other_sets_are_left(self):
        """validate, retime, gate, layouts, redo: what they alone hold is not taken; all else of them is in a final set"""
        sources = {r for s in F.SOURCES for word, _, _ in SETS[s] for r in F.expand(word)}
        for name in ("validate", "retime", "gate", "layouts", "redo"):
            for word, _, _ in SETS[name]:
                for r in F.expand(word):
                    if r not in sources and r != "count-1e17-plan-firmiana@1":
                        self.assertNotIn(r, ROWS, name)

    def test_the_settings_are_the_strongest(self):
        had = {}
        for name, lines in SETS.items():
            if name not in F.FINAL:
                for word, o, _ in lines:
                    for r in F.expand(word):
                        had.setdefault(r, []).append((o.get("layouts", 1), o["runs"], o.get("timeout")))
        for name in F.FINAL:
            for row, k, runs, limit in FINAL[name]:
                best = max((h[0], h[1]) for h in had[row])
                if name == "final-compile" and row not in F.LONG_COMPILE:
                    best = best[0], max(best[1], 10)
                self.assertEqual((k, runs), best, row)
                self.assertEqual(limit, max([h[2] for h in had[row] if h[2]], default=None), row)

    def test_the_file_holds_what_finalsets_makes(self):
        chosen = F.chosen(SETS)
        for name in F.FINAL:
            made = F.lines(name, chosen[name])
            have = ["%s%s" % (word, "".join(" %s=%d" % (k, o[k]) for k in ("runs", "layouts", "timeout") if k in o))
                    for word, o, _ in SETS[name]]
            self.assertEqual(have, made, name)

    def test_rows_to_compare_stand_together(self):
        key = {"final-clbg": lambda r: F.clbg_key(r)[:2], "final-morphic": lambda r: F.morphic_key(r)[0],
               "final-primes": lambda r: F.primes_key(r)[:3], "final-primes-4e18": lambda r: F.primes_key(r)[2],
               "final-compile": lambda r: re.sub(r"-(elm|haskell|selfhost)-(?=clean|touch)", "-", r)
               if "-clean" in r or "-touch" in r else F.compile_key(r)[1]}
        for name, k in key.items():
            blocks = []
            for row, _, _, _ in FINAL[name]:
                if not blocks or blocks[-1] != k(row):
                    blocks.append(k(row))
            self.assertEqual(len(blocks), len(set(blocks)), "%s: %s" % (name, blocks))

    def test_the_base_is_in_the_same_set_and_first(self):
        have = {r: name for name in F.FINAL for r, _, _, _ in FINAL[name]}
        for row, name in have.items():
            if row.startswith("morphic-") and not row.endswith("-bi"):
                base = "morphic-%s-bi" % F.morphic_key(row)[0].replace("-adapted", "")
                self.assertEqual(have.get(base), name, row)
        for row in ("compile-spa-haskell-clean", "compile-elmc-selfhost-touch"):
            self.assertEqual(have[re.sub("haskell|selfhost", "elm", row)], have[row])
        first = [r for r, _, _, _ in FINAL["final-primes"] if r.startswith("pagesieve-1e10-") and r.endswith("@1")][0]
        self.assertEqual(first, "pagesieve-1e10-rust-safe@1")


class Resolve(unittest.TestCase):
    """every row names a case, without building anything"""
    CASES = {c["name"]: (suite, c) for suite, c in gate.timed_cases()}

    def test_every_row_has_its_case(self):
        made = set(F.js_rows()) | set(F.compile_rows())
        morphic = gate.module(os.path.join(BENCH, "morphic", "build.py"), "morphic_build")
        for row in ROWS:
            if row.startswith(("ann-", "compile-")):
                self.assertIn(row, made)
                continue
            name = row.partition("@")[0]
            self.assertIn(name, self.CASES)
            suite, case = self.CASES[name]
            if suite == "morphic":
                self.assertIn(roc.program_of_row(name), morphic.CASES, row)
            elif case["cmd"][0].startswith("{dir}/"):
                prog = gate.program_of(case)
                if suite == "gourdon":
                    self.assertIn(prog, ("countprimes", "countsplit", "countplan", "pagesieve"), row)
                elif suite == "clbg":
                    self.assertTrue(os.path.isdir(os.path.join(BENCH, "clbg", prog)), row)
                else:
                    self.assertTrue(os.path.isdir(os.path.join(BENCH, "tasks")), row)

    def test_layouts_only_where_they_can_be_built(self):
        """gate.layout_exes: a Firmiana program, or a C reference of the Benchmarks Game"""
        for name in F.FINAL:
            for row, k, _, _ in FINAL[name]:
                if k > 1:
                    suite, case = self.CASES[row.partition("@")[0]]
                    c_ref = case["cmd"][0].startswith("{ref}/clbg/build/") and case.get("lang") == "c"
                    self.assertTrue(gate.is_firmiana(suite, case) or c_ref, row)

    def test_the_gate_reads_every_final_set(self):
        for name in F.FINAL:
            self.assertEqual(len(gate.selection(name)), len(SETS[name]))

    def test_the_parts_of_the_compile_cases(self):
        """finalsets.PARTS against the return lines of compileset.py's prog_* functions and corpusjs.py's rows"""
        for name, parts in F.PARTS.items():
            src = inspect.getsource(compileset.PROGRAMS[name])
            src = src[src.rindex("return ["):]
            self.assertEqual(re.findall(r'\("([\w-]+)", ', src), [p for p, _ in parts], name)
            for part, has_c in parts:
                tail = src[src.index('("%s"' % part):].split("\n            (")[0]
                self.assertEqual(not tail.rstrip("]\n ").endswith("None)"), has_c, part)
        self.assertEqual(set(F.PARTS), {n for n, c in compileset.CASES.items() if not c.get("corpus")})
        src = inspect.getsource(corpusjs.rows)
        self.assertIn('for who, exe in comps:\n        for kind in ("clean", "touch"):', src)
        self.assertEqual(len(F.compile_rows()), 39)

    @unittest.skipUnless(os.path.isdir(REF), "no bench/ref")
    def test_the_reference_programs_are_there_and_differ(self):
        cases = []
        for row in ROWS:
            if row.startswith(("ann-", "compile-")):
                continue
            suite, case = self.CASES[row.partition("@")[0]]
            words = [w.replace("{ref}", REF) for w in case["cmd"] + [case.get("stdin", "")] if "{ref}" in w]
            for w in words:
                self.assertTrue(os.path.exists(w), "%s: %s" % (row, w))
            if case["cmd"][0].startswith("{ref}/"):
                cases.append({"name": row, "lang": case.get("lang"), "cmd": [case["cmd"][0].replace("{ref}", REF)]})
        self.assertEqual(binguard.check(cases), [])


@unittest.skipUnless(os.path.isdir(RESULTS), "no bench/results")
class Times(unittest.TestCase):
    def test_the_long_compile_rows_and_the_cap_of_a_set(self):
        measured, written = F.medians(RESULTS), F.commented(SETS)
        for row, _, _, _ in FINAL["final-compile"]:
            if row in measured:
                self.assertEqual(measured[row] >= F.SHORT_MS, row in F.LONG_COMPILE, "%s: %s ms" % (row, measured[row]))
        for name in F.FINAL:
            total, _, unknown = F.minutes(FINAL[name], measured, written)
            self.assertEqual(unknown, [], name)
            self.assertLess(total, F.SET_CAP_MIN, name)


if __name__ == "__main__":
    unittest.main()
