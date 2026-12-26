#!/usr/bin/env python3
"""attach_js.py -- JS-d3 (docs/JS-FEATURES-DESIGN.md section 8, risk 1; scope item 7): every RUN case of the attach suite as
JavaScript.  A `RUN c` case (C only in expected.tsv) is built to JavaScript and run under node; its output must equal
expected.out (the C oracle that attach.py checks), or the case is in KNOWN with its reason.  `RUN js+c` cases are run by
attach.py itself and are skipped here.  Standard library only.

  python3 firmiana-tests/jsc/attach_js.py --elm bin/elmficJD4 [-j 4] [--only a,b] [--all]

Statuses: SAME (equal), KNOWN (refused or different, listed with its reason), JS-REFUSED / DIFF (not listed: a failure),
LISTED-SAME (listed in KNOWN but now equal: remove the entry).  `--all` also lists every case, not only the failures.
Exit status 1 when a case is JS-REFUSED, DIFF or LISTED-SAME."""
import argparse, concurrent.futures as cf, json, os, re, shutil, signal, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ATTACH = os.path.join(HERE, "..", "attach")
sys.path.insert(0, ATTACH)
import attach  # noqa: E402  (elm_json, run, mkhome)
import mkhome  # noqa: E402
import workerhome  # noqa: E402  GATES-speed: one ELM_HOME per worker thread

TITLE_RE = re.compile(r"-- ([A-Z][A-Z0-9 '\-/]+?) -{10,}")

# the attach RUN c cases that stay C only on JS-d3, with the reason (the slice that lifts it)
KNOWN = {
    "a3-c-holds-generic": "a type with its own `eq` reaches a structural `==` (List.member, a polymorphic `==`): refused by the JS-d3 eq check (Firmiana.JsEqCheck)",
    "a3-c-holds-member": "a type with its own `eq` reaches a structural `==` (List.member, a polymorphic `==`): refused by the JS-d3 eq check (Firmiana.JsEqCheck)",
    "a3-c-holds-tuple": "a type with its own `eq` reaches a structural `==` (List.member, a polymorphic `==`): refused by the JS-d3 eq check (Firmiana.JsEqCheck)",
    "a3-neq": "a type with its own `eq` reaches a structural `==` (List.member, a polymorphic `==`): refused by the JS-d3 eq check (Firmiana.JsEqCheck)",
    "a3-values": "a type with its own `eq` reaches a structural `==` (List.member, a polymorphic `==`): refused by the JS-d3 eq check (Firmiana.JsEqCheck)",
    "a3-c-holds-alias": "`==` at a custom type without `eq` (or Result) that holds a type with one: C compares field by field, slice JS-e",
    "a3-c-holds-imported": "`==` at a custom type without `eq` (or Result) that holds a type with one: C compares field by field, slice JS-e",
    "a3-c-holds-imported-both": "`==` at a custom type without `eq` (or Result) that holds a type with one: C compares field by field, slice JS-e",
    "a3-c-holds-mutual": "`==` at a custom type without `eq` (or Result) that holds a type with one: C compares field by field, slice JS-e",
    "a3-c-holds-recursive": "`==` at a custom type without `eq` (or Result) that holds a type with one: C compares field by field, slice JS-e",
    "a3-c-holds-union": "`==` at a custom type without `eq` (or Result) that holds a type with one: C compares field by field, slice JS-e",
    "a3b-eq-builtin": "`==` at a custom type without `eq` (or Result) that holds a type with one: C compares field by field, slice JS-e",
    "a3b-eq-unions": "`==` at a custom type without `eq` (or Result) that holds a type with one: C compares field by field, slice JS-e",
    "a3-bigint": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3-c-holds-dictkey": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3-f7-literal": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3-keys": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3-literals": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3-money": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3-param": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3-rigid-div": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3b-ci-keys": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3b-cmp": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3b-imported": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "g71-q1-nosig-compare": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "g71-q1-nosig-lt": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "g71-q1-nosig-plus": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "g71-q7-idiv-lifted-nosig": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "g71-q7-idiv-lifted-sig": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "g71-q7-idiv-lifted-sig-typed": "a `number`/`comparable`/`appendable` variable at a custom type (Dict and Set keys, List.product, an unannotated `x + x`): Elm's kernels on JavaScript, slice JS-e",
    "a3-c-holds-set": "a Set of a custom type with `compare` (Set keys): Elm's kernels on JavaScript, slice JS-e",
}
KNOWN_PREFIX = {
}


def reason_of(case):
    if case in KNOWN: return KNOWN[case]
    for p, r in KNOWN_PREFIX.items():
        if case.startswith(p): return r
    return None


def first_lines(out, n=6):
    lines = out.splitlines()
    for k, line in enumerate(lines):
        if TITLE_RE.match(line):
            return " / ".join(x.strip() for x in lines[k:k + n] if x.strip())
    return out.strip()[-300:].replace("\n", " ")


def one(case, elm, home):
    src = os.path.join(attach.CASES, case)
    meta = json.load(open(os.path.join(src, "case.json"))) if os.path.exists(os.path.join(src, "case.json")) else {}
    if meta.get("c_only"): return "KNOWN", "c_only (needs the C overlay: Vector in a package)"
    main = "src/" + attach.main_file(src, meta)
    work = tempfile.mkdtemp(prefix="attachjs-")
    try:
        dst = os.path.join(work, "p"); os.makedirs(dst)
        shutil.copytree(src, os.path.join(dst, "src"))
        json.dump(attach.elm_json(meta.get("deps", [])), open(os.path.join(dst, "elm.json"), "w"))
        env = dict(os.environ, ELM_HOME=home)
        rc, out = attach.run([elm, "make", main, "--output=out.js"], dst, env)
        if rc != 0:
            return "JS-REFUSED", first_lines(out)
        exp = open(os.path.join(src, "expected.out"), encoding="utf-8").read()
        p = subprocess.run(["node", "-e", "require('./out.js').Elm.%s.init()" % os.path.splitext(os.path.basename(main))[0]],
                           cwd=dst, capture_output=True, text=True, timeout=60)
        if p.stdout == exp and p.returncode == 0: return "SAME", ""
        jl, el = p.stdout.splitlines(), exp.splitlines()
        bad = next(((k, a, b) for k, (a, b) in enumerate(zip(jl, el)) if a != b), (min(len(jl), len(el)), None, None))
        return "DIFF", "exit %d, %d/%d lines, first (line, js, c): %r %s" % (p.returncode, len(jl), len(el), bad, p.stderr.strip()[-200:])
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("-j", type=int, default=4); ap.add_argument("--only")
    ap.add_argument("--all", action="store_true")
    a = ap.parse_args()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    elm = os.path.abspath(a.elm)
    table = {}
    for line in open(os.path.join(ATTACH, "expected.tsv"), encoding="utf-8"):
        if line.startswith("#") or not line.strip(): continue
        f = line.rstrip("\n").split("\t") + ["", ""]
        table[f[0]] = (f[1], f[2])
    ids = sorted(i for i, (o, k) in table.items() if o == "RUN" and k == "c")
    if a.only: ids = [i for i in ids if i in a.only.split(",")]
    home = tempfile.mkdtemp(prefix="attachjs-home-")
    mkhome.make(home)
    wh = workerhome.Homes(home)
    counts = {}; bad = []
    try:
        with cf.ThreadPoolExecutor(a.j) as ex:
            futs = {i: ex.submit(wh.wrap(one), i, elm, home) for i in ids}
            for i in ids:
                status, note = futs[i].result()
                r = reason_of(i)
                if status in ("JS-REFUSED", "DIFF") and r: status, note = "KNOWN", r + " | " + note
                elif status == "SAME" and r: status, note = "LISTED-SAME", "listed in KNOWN but now equal: remove the entry"
                counts[status] = counts.get(status, 0) + 1
                if status in ("JS-REFUSED", "DIFF", "LISTED-SAME"): bad.append(i)
                if a.all or status not in ("SAME", "KNOWN"):
                    print("%-12s %-30s %s" % (status, i, note[:600]))
    finally:
        wh.cleanup()
        shutil.rmtree(home, ignore_errors=True)
    print("attach_js: %d RUN c cases, %d same, %d known, %d js-refused, %d differ, %d listed-same%s"
          % (len(ids), counts.get("SAME", 0), counts.get("KNOWN", 0), counts.get("JS-REFUSED", 0), counts.get("DIFF", 0),
             counts.get("LISTED-SAME", 0), (": " + ", ".join(bad[:10]) + (" ..." if len(bad) > 10 else "")) if bad else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
