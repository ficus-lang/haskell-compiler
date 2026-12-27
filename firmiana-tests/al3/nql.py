#!/usr/bin/env python3
"""AL-3 (docs/notes/AL-3.md): bench/morphic/nql with 5 repetitions, checked on counters of the pool, never on time.

  python3 firmiana-tests/al3/nql.py --elm BIN [--elm-home H] [--n 13] [--out DIR]      from any place; a line "... ok" for each check

nql frees some four million cells for each repetition, all by walks of at most 13 objects. Without the looks of fmn_pool_look they stay on one
class list, in an order that gets worse each time, and 5 repetitions take 14 times one. The checks: the output; the list is short at the end:
no more than what is freed between two looks, 131072 walks of 2.5 cells, about a tenth of all cells
(with -DFMN_LOOK_WALKS=0, the same program without the looks, it holds most cells, so the check can fail); most cells handed out again
came from the bitmaps; the pool is as large as without the looks. Exit status 1 when a check fails."""
import argparse, os, re, shutil, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
END = """
__attribute__((destructor)) static void al3_end(void) {
  size_t n = 0; unsigned c; void *p;
  for (c = 2; c <= FMN_MAX_CLASS; c++) for (p = fmn_free_list[c]; p != NULL; p = *(void **)p) n++;
  fprintf(stderr, "AL3 listed %zu fresh %zu marked %zu again %zu swept %zu slabs %zu\\n", n, fmn_n_refill_fresh, fmn_n_bulk, fmn_n_refill_bits, fmn_n_swept, fmn_slab_count);
}
"""
ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home"); ap.add_argument("--n", type=int, default=13); ap.add_argument("--out")
a = ap.parse_args(); bad = 0

def check(what, ok, detail=""):
    global bad
    print("al3-nql %-60s %s" % (what, "ok" if ok else "FAIL " + detail)); bad |= not ok

work = a.out or tempfile.mkdtemp(prefix="al3nql-")
try:
    d = os.path.join(work, "nql"); shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(os.path.join(ROOT, "bench", "morphic"), d, ignore=lambda p, names: [x for x in names if x in ("elm-stuff",) or (p.endswith("morphic") and x not in ("nql", "common"))])
    env = dict(os.environ, FMN_WORKERS="0")
    if a.elm_home: env["ELM_HOME"] = a.elm_home
    q = subprocess.run([os.path.abspath(a.elm), "make", "src/Main.fmn", "--optimize", "--output=x.c"], cwd=d + "/nql", env=env, capture_output=True, text=True)
    if q.returncode: sys.exit("al3-nql FAIL make: " + (q.stdout + q.stderr)[-1500:])
    with open(d + "/nql/x.c", "a", encoding="utf-8") as f: f.write(END)
    got = {}
    for name, flags in (("looks", []), ("none", ["-DFMN_LOOK_WALKS=0"])):
        exe = os.path.join(work, "nql-" + name)
        subprocess.run(["gcc", "-std=gnu99", "-ffp-contract=off", "-O2", "-w", "-DFMN_BULK_STATS"] + flags + [d + "/nql/x.c", "-o", exe, "-lm", "-pthread"], check=True)
        r = subprocess.run([exe], input="5\nnqueens-functional\n%d\n" % a.n, env=env, capture_output=True, text=True)
        m = re.search(r"AL3 listed (\d+) fresh (\d+) marked (\d+) again (\d+) swept (\d+) slabs (\d+)", r.stderr)
        if r.returncode or not m: sys.exit("al3-nql FAIL run %s: exit %d %s" % (name, r.returncode, r.stderr[-500:]))
        got[name] = dict(zip(("listed", "fresh", "marked", "again", "swept", "slabs"), map(int, m.groups())), out=re.sub(r"\d+(\.\d+)? ms", "", r.stdout))
        print("al3-nql", name, {k: v for k, v in got[name].items() if k != "out"})
    x, o = got["looks"], got["none"]
    want = open(os.path.join(ROOT, "bench", "morphic", "nql", "expected.txt")).read()
    check("the output", x["out"] == o["out"] and (a.n != 13 or want.strip() in x["out"]), repr(x["out"]))
    check("without looks most free cells are on the class list", o["swept"] == 0 and o["listed"] > 0.5 * o["fresh"], str(o))
    check("with them few are: at most 1 in 5 of the cells", x["listed"] <= 0.2 * x["fresh"], str(x))
    check("cells handed out from the bitmaps: at least 3 times each", x["again"] >= 3 * x["fresh"], str(x))
    check("the pool is not larger", x["slabs"] <= o["slabs"], "%s %s" % (x, o))
finally:
    if not a.out: shutil.rmtree(work, ignore_errors=True)
sys.exit(1 if bad else 0)
