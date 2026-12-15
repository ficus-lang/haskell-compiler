#!/usr/bin/env python3
"""gateverdict.py -- the per-step verdicts of one gates.sh run in an nq log (GATES-speed part 5; nq/run.sh calls it).

  gateverdict.py --log LOG --start LINE --steps "a b c" --gates GATES_SH --expected nq/expected.txt --failre RE [--end HH:MM:SS]
  gateverdict.py --explain GATES_SH        the expected form parsed from each step's comment (or why there is none)

Prints one line per wanted step: "name pass|fail|missing seconds [reason]". A step fails when
  1. a line matches FAILRE (the old check of nq/run.sh), or `runtime` does not print 0 first;
  2. a line is an argparse error ("usage: ...", "prog: error: ...") or the gate's exit status line
     "--- exit status N (script.py)" (gatelock.sh logs it for a Python command that exits non-zero);
  3. the step's comment in gates.sh has an "expected: ..." text and its counts are not found in the step's output;
  4. a line is "SKIP ..." or "name: SKIP ..." (GATES-R4a; --allow-skip turns this off, for a run by hand);
  5. a line reports zero work (0 runs, builds, cases, ...; "total 0 mutations"), or the step printed nothing;
  6. elmdiff: a line names a package or app with a difference.
A line of nq/expected.txt ("step exact-line") exempts that line from 1, 2, 4, 5 and 6, and when it is present in the output it also
stands for the expected result of 3 (a by-design count such as e1p-identity's 8 failures). Lines "--- detail: ..." (gates.sh: the
FAIL and DIFF lines of the step's full output) are for reading only and count for nothing.

Matching of 3: the text after "expected:" without its parenthetical remarks, up to the first ';', split at ', '. A number
written ">=N" is a minimum (a count that may grow), any other number is exact, and both match whole numbers only. Each item
must be found in some output line: literally (':' and '(s)' ignored, spaces collapsed), or by its "N word" pairs (a plural s optional: "0 failure(s)"), or as a bare
count line (grep -c) equal to its first number, or "N cases" as the sum of a printed {'PASS': n, ...} dict. "a/b/c" = the values
of a printed dict in order; "no X" = no line contains X; "... xK" = K lines; an item with a placeholder N, or "as <step>", is skipped.
"<step>: SKIP" (no WASI_SDK_PATH) stands for every item. Steps in NO_FORM have an expected text that their own output cannot
show; they keep checks 1 and 2 only, as do steps without an expected text.
"""
import argparse, os, re, sys

# expected text present, but not checkable from the step's output: why
NO_FORM = {
    "wasm-bench": "report only, never fails (N ratios, or baseline written)",
}
NUM = re.compile(r"(>=)?(\d+)")
DETAIL = "--- detail: "
SKIPLINE = re.compile(r"^([\w-]+: )?SKIP\b")
ZERO = re.compile(r"(?<![\w.])0 (runs|builds|cases|checks|programs|compiles|comparisons|trials|seeds)\b|\btotal 0 mutations\b")
ELMDIFF = re.compile(r"^(VERDICT_DIFF|CRASH_OR_TIMEOUT_DIFF|ERROR_DIFF|ERROR_TEXT_DIFF|BROKEN_OUTPUT|VERSION_BOUND|OUTPUT_REORDERED|OUTPUT_RENAMED|OUTPUT_COSMETIC)\s")
ARGPARSE = re.compile(r"^(usage: |[\w./-]+: error: )")
EXIT = re.compile(r"^--- exit status \d+ \(")
HDR = re.compile(r"^=== ([a-z0-9-]+) (\d\d):(\d\d):(\d\d)$")
END = re.compile(r"^--- gatelock: end ([a-z0-9-]+) (\d\d):(\d\d):(\d\d)$")     # gatelock.sh: the end of a step before a lock wait


def strip_parens(t):
    out, depth = [], 0
    for ch in t:
        if ch == "(": depth += 1; continue
        if ch == ")":
            if depth == 0: break          # the ")" that closes "(expected: ...)"
            depth -= 1; continue
        if depth == 0: out.append(ch)
    return "".join(out)


def expected_texts(gates):
    """step -> the raw expected text of its comment (the step line, or a '#   expected:' line right after it)"""
    res, last = {}, None
    for line in open(gates, encoding="utf-8", errors="replace"):
        m = re.match(r"^step ([a-z0-9-]+)", line)
        if m:
            last = m.group(1)
            k = line.find("expected: ")
            if k >= 0: res[last] = line[k + len("expected: "):].strip()
            continue
        m = re.match(r"^#\s+expected: (.*)", line)
        if m and last and last not in res: res[last] = m.group(1).strip(); continue
        last = None
    return res


def items_of(text):
    t = strip_parens(text).split(";")[0]
    return [i.strip() for i in t.split(", ") if i.strip()]


def norm(s):
    return " ".join(s.replace("(s)", "").replace(":", " ").split())


def pairs(item):
    """the "N word" pairs: [(">=" or "", N, word)]; a digit inside a word (t1c2, p1) is not a count"""
    return re.findall(r"(?<![\w.])(>=)?(\d+) ([A-Za-z][\w-]*)", norm(item))


def dict_values(line):
    m = re.search(r"\{('[^']*': \d+(, )?)+\}", line)
    return [int(v) for v in re.findall(r"': (\d+)", m.group(0))] if m else None


def fits(op, want, got):
    return got >= int(want) if op else got == int(want)


def literal(ni, nl):
    """ni (normalised item) found in nl: the text as written, its numbers whole numbers, a ">=N" number at least N"""
    pat, mins, last = [], [], 0
    for m in NUM.finditer(ni):
        pat.append(re.escape(ni[last:m.start()])); last = m.end()
        if m.group(1): pat.append(r"(?<![\d.])(\d+)(?!\d)"); mins.append(int(m.group(2)))
        else: pat.append(r"(?<!\d)(?<!\d\.)%s(?!\d)" % m.group(2))
    pat.append(re.escape(ni[last:]))
    return any(all(int(g) >= n for g, n in zip(m.groups(), mins)) for m in re.finditer("".join(pat), nl))


def item_ok(item, lines):
    m = re.match(r"^no (.+)$", item)
    if m: return not any(m.group(1) in l for l in lines)
    if re.match(r"^(>=)?\d+(/(>=)?\d+)+$", item):
        want = NUM.findall(item)
        return any(v is not None and len(v) == len(want) and all(fits(o, n, x) for (o, n), x in zip(want, v))
                   for v in map(dict_values, lines))
    k = 1
    m = re.match(r"^(.*) x(\d+)$", item)
    if m: item, k = m.group(1), int(m.group(2))
    ni, ps = norm(item), pairs(item)
    first = re.match(r"^(>=)?(\d+)\b", ni)
    name = re.match(r"^(.*?:)\s+(>=)?\d", item)           # "wasm-ports: 186 cases": the line must carry that name
    name = norm(name.group(1)) if name else ""
    def one(l):
        nl = norm(l)
        if ni and literal(ni, nl): return True
        if ps and name in nl and all(any(fits(o, n, int(g)) for g in re.findall(r"(?<![\w.])(\d+) %ss?\b" % re.escape(w[:-1] if w.endswith("s") else w), nl))
                                     for o, n, w in ps): return True
        if first and re.match(r"^\d+$", l.strip()) and fits(first.group(1), first.group(2), int(l)): return True     # a bare count (grep -c)
        if first and ps and ps[0][2] == "cases":
            v = dict_values(l)
            if v is not None and fits(first.group(1), first.group(2), sum(v)): return True
        return False
    return sum(1 for l in lines if one(l)) >= k


def check_expected(step, text, lines, exempt_present):
    if step in NO_FORM or text is None: return None
    if exempt_present: return None
    if any(re.match(r"^%s: SKIP\b" % re.escape(step), l) for l in lines): return None     # only reached when the skip is allowed
    for it in items_of(text):
        if re.search(r"(^|\s)N(\s|$)", it): continue
        if it.startswith("as "): continue        # "as examples": a reference to another step, not output
        if not item_ok(it, lines): return "expected %r not found" % it
    return None


def evidence(step, lines, all_lines, allow_skip):
    """why the step's output is no proof of a pass, or None; `lines`: without those nq/expected.txt allows"""
    for l in lines:
        if not allow_skip and SKIPLINE.match(l): return "skipped: " + l[:120]
        if ZERO.search(l): return "nothing was run: " + l[:120]
        if step == "elmdiff" and ELMDIFF.match(l): return "difference not listed in nq/expected.txt: " + l[:120]
    if step != "summary" and not any(l.strip() and not l.startswith("--- ") for l in all_lines): return "no output"
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--log"); ap.add_argument("--start", type=int, default=1); ap.add_argument("--steps", default="")
    ap.add_argument("--gates", required=True); ap.add_argument("--expected"); ap.add_argument("--failre", default="")
    ap.add_argument("--end"); ap.add_argument("--explain", action="store_true"); ap.add_argument("--allow-skip", action="store_true")
    a = ap.parse_args()
    exp = expected_texts(a.gates)
    if a.explain:
        names = [re.match(r"^step ([a-z0-9-]+)", l).group(1) for l in open(a.gates) if re.match(r"^step [a-z0-9-]+", l)]
        for n in names:
            if n in NO_FORM: print("%-14s FAILRE only: %s" % (n, NO_FORM[n]))
            elif n not in exp: print("%-14s FAILRE only: no expected text in its comment" % n)
            else: print("%-14s %s" % (n, " | ".join(items_of(exp[n]))))
        return 0
    ok_lines = set()
    # --expected (nq/run.sh: the main checkout's) and the nq/expected.txt that goes with these gates: a branch's own exceptions count
    for path in (a.expected, os.path.join(os.path.dirname(os.path.abspath(a.gates)), "..", "nq", "expected.txt")):
        if not path: continue
        try:
            for l in open(path, encoding="utf-8"):
                l = l.rstrip("\n")
                if l and not l.startswith("#") and " " in l: ok_lines.add(tuple(l.split(" ", 1)))
        except OSError: pass
    failre = re.compile(a.failre) if a.failre else None
    out, start, cur, order = {}, {}, None, []
    end = None
    for line in open(a.log, encoding="utf-8", errors="replace").read().split("\n")[a.start - 1:]:
        m = END.match(line)
        if m:
            if m.group(1) in start: end_of[m.group(1)] = int(m.group(2)) * 3600 + int(m.group(3)) * 60 + int(m.group(4))
            continue
        m = HDR.match(line)
        if m:
            t = int(m.group(2)) * 3600 + int(m.group(3)) * 60 + int(m.group(4))
            if cur is not None and cur not in end_of: end_of[cur] = t
            if m.group(1) == "DONE": cur = None; continue
            cur = m.group(1); start[cur] = t; out[cur] = []; order.append(cur)
            continue
        if cur is not None: out[cur].append(line)
    if a.end:
        h, mi, s = map(int, a.end.split(":")); end = h * 3600 + mi * 60 + s
    for s in a.steps.split():
        if s not in out: print(s, "missing", 0); continue
        dur = end_of.get(s, end if end is not None else start[s]) - start[s]
        if dur < 0: dur += 86400
        lines = [l for l in out[s] if not l.startswith(DETAIL)]
        why = None
        for l in lines:
            if (s, l) in ok_lines: continue
            if failre and failre.search(l): why = "failure line: " + l[:120]; break
            if ARGPARSE.match(l): why = "argument error: " + l[:120]; break
            if EXIT.match(l): why = l[4:120]; break
        if why is None and s == "runtime" and (not lines or lines[0] != "0"): why = "runtime: first line is not 0"
        if why is None: why = evidence(s, [l for l in lines if (s, l) not in ok_lines], lines, a.allow_skip)
        if why is None:
            why = check_expected(s, exp.get(s), lines, any((s, l) in ok_lines for l in lines))
        print(s, "fail" if why else "pass", dur, *(["--", why] if why else []))
    return 0


end_of = {}

if __name__ == "__main__":
    sys.exit(main())
