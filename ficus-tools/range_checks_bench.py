#!/usr/bin/env python3
"""RANGE-2 (docs/RANGE-CHECKS-DESIGN.md): the cost of the bounds tests of `Vector.get` and `Vector.set` in a fused loop over a range.
User cycles and instructions per element (perf stat, the fastest of --runs runs, --rc, -O2, gcc and clang) of the C as generated
("checked") against the same C with the test of `get` taken out ("unsafeGet"), also that of `set` ("both"), and with the design's one
test before the loop and a second loop without tests ("guarded", with the growth of the object's text). All variants are text patches
of the functions Iter.foldlHelp and must print the same.

  python3 ficus-tools/range_checks_bench.py --elm BIN --elm-home H --out DIR [--runs 5] [--n 10000] [--only "sum Int,update"]
"""
import argparse, json, os, re, subprocess, sys

RT = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "targets", "c")
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
ap = argparse.ArgumentParser()
ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--out", required=True)
ap.add_argument("--runs", type=int, default=5); ap.add_argument("--n", type=int, default=10000); ap.add_argument("--only", default="")
A = ap.parse_args()
ELM, OUT, RUNS, N, TOTAL = os.path.abspath(A.elm), os.path.abspath(A.out), A.runs, A.n, 3 * 10 ** 8
ONLY = [o for o in A.only.split(",") if o]
ENV = dict(os.environ, ELM_HOME=os.path.abspath(A.elm_home))
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
SHAPES = {"full": ("0 .. Vector.length v - 1", N), "step 3": ("0 .. 3 .. Vector.length v - 1", N // 3 + 1), "part": ("lo .. hi", N - 200 if N > 1000 else N - 2)}
T = {"Int": dict(ty="Int", zero="0", make="identity", toint="", mul="* 3 + 1"),
     "Word8": dict(ty="Word8", zero="(Word8.fromInt 0)", make="Word8.fromInt", toint="Word8.toInt ", mul="* Word8.fromInt 3 + Word8.fromInt 1")}
SRC = """module B exposing (main)

import Iter
import Vector exposing (Vector)
import Word8 exposing (Word8)


body : Int -> Int -> Vector %(ty)s -> %(acc)s -> %(acc)s
body lo hi v acc0 =
    %(range)s |> Iter.foldl (\\i acc -> %(expr)s) acc0


rep : Int -> Int -> Int -> Vector %(ty)s -> Int -> Int
rep k lo hi v acc =
    if k <= 0 then
        acc + %(last)s

    else
        %(next)s


bounds : Vector Int
bounds =
    Vector.fromList [ %(lo)d, %(hi)d, %(reps)d ]


at : Int -> Int
at i =
    Maybe.withDefault 0 (Vector.get i bounds)


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> let _ = Debug.log "r" (rep (at 2) (at 0) (at 1) (Vector.initialize %(n)d (\\i -> %(make)s (modBy 251 i))) 1) in ( (), Cmd.none )
        , update = \\_ _ -> ( (), Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""
def source(el, shape, op):
    t = T[el]; rng, cnt = SHAPES[shape]
    get = "Maybe.withDefault %s (Vector.get i %s)" % (t["zero"], "acc" if op == "update" else "v")
    d = dict(t, lo=100 if N > 1000 else 1, range=rng, n=N, hi=N - 101 if N > 1000 else N - 2, reps=TOTAL // cnt)
    if op == "update":
        d.update(acc="Vector " + t["ty"], expr="Vector.set i (%s %s) acc" % (get, t["mul"]), last=t["toint"] + "(Maybe.withDefault %s (Vector.get 3 v))" % t["zero"],
                 next="rep (k - 1) lo hi (body lo hi v) acc")
        s = SRC % d
        s = s.replace("-> Vector %s -> Vector %s -> Vector %s\nbody lo hi v acc0" % ((t["ty"],) * 3), "-> Vector %s -> Vector %s\nbody lo hi v" % ((t["ty"],) * 2)).replace(" acc) acc0", " acc) v")
        return s
    x = t["toint"] + ("(%s)" % get)
    d.update(acc="Int", expr=("acc + " if op == "sum" else "acc * 31 + ") + x, last="0", next="rep (k - 1) lo hi v (body lo hi v acc)")
    return SRC % d
GET = re.compile(r"if \(INT64_C\(0\) <= (\w+)\) \{\n\s*int64_t (\w+) = FIC_VECTOR_LEN\(\w+\);\n\s*(\w+) = \(\1 < \2\);\n\s*\} else \{\n\s*\3 = 0;\n\s*\}")
SET = re.compile(r"if \(FIC_VECTOR_IN_RANGE\(FIC_CHECK_UNIQUE\((\w+)\), (\w+)\)\)")
def unchecked(c, sets):
    out, at, n = [], 0, 0
    for m in re.finditer(r"^/\* c\d+ author/project:Iter\.foldlHelp .*?^\}\n", c, flags=re.M | re.S):
        f = m.group(0)
        f, k = GET.subn(r"\3 = 1;", f); n += k
        if sets: f, k = SET.subn("if (1)", f); n += k
        out += [c[at:m.start()], f]; at = m.end()
    assert n, "nothing patched"
    return "".join(out) + c[at:]
def proto(c, step):
    out, at, n = [], 0, 0
    for m in re.finditer(r"^/\* c\d+ author/project:Iter\.foldlHelp .*?^\}\n", c, flags=re.M | re.S):
        f = m.group(0); g = GET.search(f)
        if not g: continue
        vec = re.search(r"FIC_VECTOR_LEN\((\w+)\)", f).group(1)
        head = re.search(r"^static (.*?) (f\d+_foldlHelp)\((.*)\) \{\n", f, flags=re.M)
        st = re.search(r"fic_s_iie (\w+)", head.group(3)).group(1); args = ", ".join(a.split()[-1] for a in head.group(3).split(","))
        fast = SET.sub("if (1)", GET.sub(r"\3 = 1;", f)).replace(head.group(2) + "(", head.group(2) + "_fast(", 1)
        div = "" if step == 1 else " / %d" % step
        guard = "  if (%(s)s.f0 > 0 && !%(s)s.f2 && %(s)s.f1 >= 0 && %(s)s.f1 < FIC_VECTOR_LEN(%(v)s) && %(s)s.f0 - 1 <= (FIC_VECTOR_LEN(%(v)s) - 1 - %(s)s.f1)%(d)s) return %(f)s_fast(%(a)s);\n" % dict(s=st, v=vec, d=div, f=head.group(2), a=args)
        out += [c[at:m.start()], fast, f[:head.end()], guard, f[head.end():]]; at = m.end(); n += 1
    assert n
    return "".join(out) + c[at:]
def textsize(f, cc):
    subprocess.run([cc, "-std=c99", "-O2", "-ffp-contract=off", "-I", RT, "-c", f + ".c", "-o", "x.o"], check=True)
    return int(subprocess.run(["size", "x.o"], capture_output=True, text=True).stdout.splitlines()[1].split()[0])
def cycles(exe):
    best, text = None, None
    for _ in range(RUNS):
        r = subprocess.run(CAP + ["perf", "stat", "-x,", "-e", "cycles:u,instructions:u", exe], capture_output=True, text=True)
        c = [int(l.split(",")[0]) for l in r.stderr.splitlines() if "cycles" in l or "instructions" in l]
        text = "".join(l for l in (r.stdout + r.stderr).splitlines(True) if l.startswith("r:"))
        best = c if best is None or c[0] < best[0] else best
    return best, text
os.makedirs(os.path.join(OUT, "src"), exist_ok=True); os.chdir(OUT); rows = []
json.dump(ELM_JSON, open("elm.json", "w"))
for op in ("sum", "hash", "update"):
    for el in T:
        for shape in SHAPES:
            tag = "%s %s %s" % (op, el, shape)
            if ONLY and not any(o in tag for o in ONLY): continue
            base = tag.replace(" ", "_")
            open("src/B.fic", "w").write(source(el, shape, op))
            p = subprocess.run([ELM, "make", "src/B.fic", "--output=" + base + ".c", "--rc"], capture_output=True, text=True, env=ENV)
            if p.returncode: sys.exit(tag + (p.stdout + p.stderr)[-1500:])
            c = open(base + ".c").read()
            variants = {"checked": c, "unsafeGet": unchecked(c, False)}
            if op == "update": variants["both"] = unchecked(c, True)
            variants["guarded"] = proto(c, 3 if "3" in shape else 1)
            for cc in ("gcc", "clang"):
                res, outs = {}, set()
                for v, text in variants.items():
                    f = "%s_%s" % (base, v); open(f + ".c", "w").write(text)
                    b = subprocess.run([cc, "-std=c99", "-O2", "-ffp-contract=off", "-I", RT, f + ".c", "-o", f + "_" + cc, "-lm"], capture_output=True, text=True)
                    if b.returncode: sys.exit(b.stderr[-800:])
                    res[v], o = cycles("./" + f + "_" + cc); outs.add(o)
                assert len(outs) == 1 and "" not in outs, outs
                row = dict(op=op, el=el, shape=shape, cc=cc, **{v: [x / TOTAL for x in r] for v, r in res.items()}); rows.append(row)
                print("%-22s %-6s" % (tag, cc), "  ".join("%s %.2f cyc %.2f ins" % (v, r[0] / TOTAL, r[1] / TOTAL) for v, r in res.items()),
                      "  cost", " ".join("%+.0f%%" % (100 * (res["checked"][0] / res[v][0] - 1)) for v in res if v != "checked"), ("text %+d bytes" % (textsize(base + "_guarded", cc) - textsize(base + "_checked", cc))), flush=True)
json.dump(rows, open("rows.json", "w"), indent=1)
