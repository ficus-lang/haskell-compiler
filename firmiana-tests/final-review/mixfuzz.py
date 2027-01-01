#!/usr/bin/env python3
"""REV-5: readorder-review/fuzz.py with the shapes of several December changes in one program: one record with more than 255 references (every third
seed), strings that grow in place, closures that hold records and give records (twice, pick, runAll), and (odd seeds) every case as processes
of Concurrent: the arguments are shared with them or sent, the results come back. The reference is Elm 0.19.3 with vecshim in both kinds.

  python3 firmiana-tests/final-review/mixfuzz.py --elm B --elm-ref bin/elm0193 --elm-home H --seeds 1-40 [--minutes 1] [-j 2] [--wasm] [--keep DIR] [--print]

Builds: even seeds clang -O0 ASan+UBSan, tcc FMN_DROP_ALL, tcc FMN_CHECK, and one pass off; odd seeds the same with 0, 2 and 8 workers (FMN_DROP_ALL
by gcc), and gcc TSan. Every second pair of seeds also one of gcc -O2, clang -O2, WASM. 0 objects live. FMN_STRICT_CHECKS=1. Run it inside one memory-limited scope."""
import argparse, concurrent.futures as cf, os, re, shutil, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE + "/../readorder-review"); sys.path.insert(0, HERE)
import fuzz as F
from norm import norm

SW = F.SW + ["NO_KNOWN", "NO_INLINE", "NO_RECABI", "NO_STRGROW", "NO_LATE_SPEC", "NO_CLORET", "NO_CONSTLET", "NO_REUSE"]
I, S = ("I",), ("S",)
MORE = '''

twice : (a -> a) -> a -> a
twice f x =
    f (f x)


pick : Bool -> (Int -> a) -> (Int -> a) -> a
pick b f g =
    if b then
        f 1

    else
        g 2


runAll : Vector (Int -> a -> a) -> a -> a
runAll fs x =
    Vector.foldl (\\f y -> f (Vector.length fs) y) x fs


short : String -> String
short s =
    if String.length s > 40 then
        String.right 7 s

    else
        s
'''


F.PRELUDE += MORE


class Mix(F.Gen):
    wide = None

    def records(self):
        super().records()
        if self.seed % 3 == 0:
            refs = self.r.choice([250, 254, 255, 256, 257, 258, 300]); n = len(self.recs); full = lambda k: max(self.parts(("R", j), k, refs) for j in range(n))
            k = self.r.choice([k for k in range(n) if full(k) < 3500] or [n - 1]); own = self.recs[k]      # 4000 parts: findings/BigType.elm
            self.wide = k; self.fill = ["f%03d" % i for i in range(refs)]; self.own = own
            ty = ["%s : %s" % (n, self.ty(t)) for n, t in own] + [f + " : String" for f in self.fill]; self.r.shuffle(ty)
            i = next(i for i, s in enumerate(self.out) if s.startswith("type alias R%d =" % k))
            self.out[i] = "type alias R%d =\n    { %s }\n" % (k, ", ".join(ty))
            self.out.append("new%d : %s\nnew%d %s =\n    { %s }\n" % (k, " -> ".join([self.ty(t, False) for _, t in own] + ["R%d" % k]), k, " ".join("z" + n for n, _ in own),
                ", ".join(["%s = z%s" % (n, n) for n, _ in own] + ['%s = "%s"' % (f, "abcdefg"[j % 7]) for j, f in enumerate(self.fill)])))
            self.out.append("hash%d : R%d -> String\nhash%d x =\n    String.fromInt (String.foldl (\\c a -> modBy 1000003 (a * 31 + Char.toCode c)) 7 (String.concat [ %s ]))\n" % (k, k, k, ", ".join("x." + f for f in self.fill)))
            self.recs[k] = own + [(self.fill[j], S) for j in (0, 100, refs - 1)]   # what expressions name

    def parts(self, t, k, refs):
        if t[0] == "R": return 1 + refs * (t[1] == k) + sum(self.parts(u, k, refs) for _, u in self.recs[t[1]])
        return 1 + sum(self.parts(u, k, refs) for u in t[1:])

    def new(self, t, e): return "(new%d %s)" % (t[1], " ".join(e(u) for _, u in self.own))

    def leaf(self, t):
        if t[0] == "R" and t[1] == self.wide: return self.new(t, self.leaf)
        return super().leaf(t)

    def build(self, t, d, sc):
        r = self.r; x = r.random()
        if d > 0 and t[0] in "RVSGX" and x < 0.16:
            n, i, m = self.name("u"), self.name("i"), self.name("i"); in_ = self.bind(sc, (n, t), (n, t)); a = self.some(t, sc) or self.leaf(t)
            f = lambda k: "\\%s -> %s" % (k, self.e(t, d - 1, sc + [(k, I)]))
            if x < 0.05: return "(twice (\\%s -> %s) %s)" % (n, self.e(t, d - 1, in_), a)
            if x < 0.11: return "(pick (%s) (%s) (%s))" % (self.cond(d - 1, sc), f(i), f(m))
            n2 = self.name("u"); two = self.bind(sc, (n2, t), (n2, t))
            return "(runAll (Vector.fromList [ \\%s %s -> %s, \\%s %s -> %s ]) %s)" % (i, n, self.e(t, d - 1, in_ + [(i, I)]), m, n2, self.e(t, d - 1, two + [(m, I)]), a)
        if t[0] == "S" and x < 0.8: v = self.some(t, sc) or self.leaf(t); return "(short (%s ++ %s))" % ((v, self.e(t, d - 1, sc)) if r.random() < 0.8 else (self.e(t, d - 1, sc), v))
        if t[0] == "R" and t[1] == self.wide:
            if x > 0.85: return self.new(t, lambda u: self.e(u, d - 1, sc))
            o = self.some(t, sc) or self.e(t, d - 1, sc); pre = ""; fs = self.recs[t[1]]
            if not re.fullmatch(r"[a-z]\w*", o): n = self.name("o"); pre = "let %s = %s in " % (n, o); o = n; sc = self.bind(sc, (o, t))
            own = self.bind([], (o, t)) * 2
            return "(%s{ %s | %s })" % (pre, o, ", ".join("%s = %s" % (f, self.e(u, d - 1, sc + own)) for f, u in r.sample(fs, r.randint(1, len(fs)))))
        return super().build(t, d, sc)

    def show(self, t):
        if t[0] == "R" and t[1] == self.wide and t not in self.shows:
            n = "show%d" % len(self.shows); self.shows[t] = n
            b = '"{" ++ ' + ' ++ "," ++ '.join("%s x.%s" % (self.show(u), f) for f, u in self.own) + ' ++ hash%d x ++ "}"' % t[1]
            self.out.append("%s : %s -> String\n%s x =\n    %s\n" % (n, self.ty(t), n, b)); return n
        return super().show(t)

    def __init__(self, seed): super().__init__("mix%d" % seed); self.seed = seed

    # odd seeds: the two texts (Elm, Firmiana) differ only in `caseN` and `main`
    def workers(self):
        r = self.r; self.records(); es, fs, calls = [], [], []
        self.out.append('showB : Bool -> String\nshowB b =\n    if b then "T" else "F"\n'); self.out.append("showG : (Int -> Int) -> String\nshowG g =\n    String.fromInt (g 3)\n")
        self.out.append('showX : Term -> String\nshowX t =\n    case t of\n        Term v n -> "X" ++ String.join "," (List.map String.fromInt (Vector.toList v)) ++ ":" ++ String.fromInt n\n        Pair a b -> "<" ++ showX a ++ "," ++ showX b ++ ">"\n        Leaf s -> s\n')
        for c in range(self.cases):
            if r.random() < 0.3: f, ps, t = self.loop(); us = [u for _, u in ps]
            else: self.function(); f, us, t = self.funs[-1]
            ks = ["k%d" % i for i in range(len(us))]; lim = [(u if u != I else I) for u in us]; loop = f.startswith("lp")
            val = lambda i, u: str(r.randint(1, 4)) if loop and i == 0 else self.leaf(u) if r.random() < 0.5 else self.e(u, 1, [])
            sh = self.show(t); kept = "".join(" ++ %s %s" % (self.show(u), k) for k, u in zip(ks, us)); app = "%s %s" % (f, " ".join(ks))
            sig = "case%d : %s -> " % (c, " -> ".join(self.ty(u, False) for u in lim)); head = "\ncase%d %s =\n    " % (c, " ".join(ks))
            es.append(sig + "String" + head + "%s (%s) ++ %s (%s)%s\n" % (sh, app, sh, app, kept))
            spawn = "Concurrent.spawn (Task.succeed () |> Task.map (\\_ -> %s))" % app
            j = r.randrange(len(us)); sent = "Concurrent.spawnWith (\\box -> Concurrent.receive box |> Task.map (\\m -> %s %s)) |> Task.andThen (\\p -> Concurrent.send (Concurrent.address p) %s |> Task.map (\\_ -> p))" % (f, " ".join("m" if i == j else k for i, k in enumerate(ks)), ks[j])
            two = [r.choice([spawn, sent]), r.choice([spawn, sent])]
            fs.append(sig + "Task Never String" + head + "%s |> Task.andThen (\\p1 -> %s |> Task.andThen (\\p2 -> Concurrent.await p1 |> Task.andThen (\\r1 -> Concurrent.await p2 |> Task.map (\\r2 -> out %s r1 ++ out %s r2%s))))\n" % (two[0], two[1], sh, sh, kept))
            calls.append("case%d %s" % (c, " ".join(val(i, u) for i, u in enumerate(us))))
        common = "\n\n".join(self.out); end = "update = \\%s m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n"
        elm = common + "\n\n" + "\n\n".join(es) + "\n\nmain : Program () () ()\nmain =\n    Platform.worker { init = \\_ -> ( run (), Cmd.none ), " + end % "_" + "\n\nrun : () -> ()\nrun _ =\n    let\n        _ = log \"all\" [ %s ]\n    in\n    ()\n" % ", ".join(calls)
        fmn = common + "\n\n" + "\n\n".join(fs) + '''

out : (a -> String) -> Exit Never a -> String
out f e =
    case e of
        Done x -> f x
        _ -> "EXIT"


each : (a -> Task Never b) -> List a -> List b -> Task Never (List b)
each f xs acc =
    case xs of
        [] -> Task.succeed (List.reverse acc)
        x :: rest -> f x |> Task.andThen (\\y -> each f rest (y :: acc))


type Msg
    = Got (List String)


main : Program () () Msg
main =
    Platform.worker { init = \\_ -> ( (), Task.perform Got (each Concurrent.spawn [ %s ] [] |> Task.andThen (\\ps -> each (\\p -> Concurrent.await p |> Task.map (out identity)) ps [])) ), update = \\(Got xs) m -> let _ = log "all" xs in ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }
''' % ", ".join(calls)
        quiet = lambda s: s.replace('    log ("t" ++ String.fromInt k) n', "    modBy 100003 (n + k)")
        imp = "import Concurrent exposing (Exit(..))\nimport Task exposing (Task)\n"
        return quiet(F.finish(elm, self)), quiet(F.finish(fmn, self)).replace("import Vector ", imp + "import Vector ", 1)


def texts(seed):
    g = Mix(seed); g.cases = 3 if seed % 3 == 0 else 7
    if seed % 2: return g.workers()
    F.CASES = 7; t = F.finish(g.program(), g); return t, t


def one(a, env, tmp, seed):
    if a.minutes and time.time() - a.t0 > 60 * a.minutes: return [("late", "")]
    proj = os.path.join(tmp, "s%d" % seed); os.makedirs(proj + "/src"); os.makedirs(proj + "/ref/src"); out = []
    for d in (proj, proj + "/ref"): shutil.copy(HERE + "/elm.json", d)
    shutil.copy(HERE + "/../vecshim/Vector.elm", proj + "/ref/src")
    elm, fmn = texts(seed); want, why = F.reference(a, env, proj, elm)
    if want is None: return [("skip", "seed %d: %s" % (seed, why))]
    want = norm(want); par = seed % 2; sw = SW[seed // 2 % len(SW)]; G, C = ["-DFMN_DROP_ALL"], ["-DFMN_CHECK"]
    extra = [("clangO2", "clang", ["-O2"]), ("gccO2", "gcc", ["-O2"])] + ([("wasm", "wasm", ["-O2"])] if a.wasm and not par else [])
    if seed % 3 == 0: extra = extra[:1]                     # gcc -O2 needs more than a minute for a record this wide
    every = [("asan", "clang", F.SAN), ("dropall", "gcc" if par else "tcc", ["-O0"] + G), ("check", "tcc", C)] + ([("tsan", "gcc", ["-O0", "-g", "-fsanitize=thread"])] if par else []) + ([extra[seed // 4 % len(extra)]] if seed % 4 < 2 else [])
    for tag in ["on", sw]:
        more = {"FIRMIANA_" + s: "1" for s in (F.SW[:-1] if tag == "ALL" else [tag] if tag != "on" else [])}
        open(proj + "/src/Main.fmn", "w").write(fmn.replace("TAIL(", "("))
        rc, so, se = F.sh([a.elm, "make", "src/Main.fmn", "--output=%s.c" % tag, "--rc"], cwd=proj, env=dict(env, **more))
        if rc: out.append(("bad", "seed %d %s does not compile: %s" % (seed, tag, re.sub(r"(Verifying|Compiling)[^\n]*", "", so + se)[-900:]))); continue
        for what, cc, fl in every if tag == "on" else every[1:2]:
            exe = "./" + tag + what
            cmd = [os.environ["WASI_SDK_PATH"] + "/bin/clang", "--target=wasm32-wasip1"] + F.CC + fl + [tag + ".c", "-o", exe, "-lm", "-Wl,-z,stack-size=8388608"] if cc == "wasm" else [cc] + F.CC + fl + ["-pthread", tag + ".c", "-o", exe, "-lm"]
            rc, so, se = F.sh(cmd, cwd=proj)
            if rc: out.append(("bad", "seed %d %s %s: C compiler: %s" % (seed, tag, what, se[:500]))); continue
            for w in ("0", "2", "8") if par else (None,):
                rc, so, se = F.sh(["wasmtime", exe] if cc == "wasm" else ["setarch", "-R", exe] if what == "tsan" else [exe], 60, cwd=proj, env=dict(env, FMN_WORKERS=w) if w else env)
                live = "0 bad, 0 live after the free" in se if "-DFMN_DROP_ALL" in fl else " live 0 " in se
                if rc or so != want or not live or "WARNING: Thread" in se or re.search(r"faults [1-9]", se): out.append(("bad", "seed %d %s %s workers %s: exit %d, %s, %s" % (seed, tag, what, w, rc, "output ok" if so == want else "OUTPUT DIFFERS", se[:700])))
                else: out.append(("ok", ""))
    if not any(k == "bad" for k, _ in out): shutil.rmtree(proj)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm"); ap.add_argument("--elm-ref"); ap.add_argument("--elm-home"); ap.add_argument("--seeds", default="1-40"); ap.add_argument("--keep"); ap.add_argument("--minutes", type=float)
    ap.add_argument("-j", type=int, default=2); ap.add_argument("--wasm", action="store_true"); ap.add_argument("--print", action="store_true")
    a = ap.parse_args(); lo, hi = map(int, a.seeds.split("-")); a.t0 = time.time()
    if a.print: print(texts(lo)[1].replace("TAIL(", "(")); return 0
    a.elm = os.path.abspath(a.elm); a.elm_ref = os.path.abspath(a.elm_ref)
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env.update(ELM_HOME=os.path.abspath(a.elm_home), ASAN_OPTIONS="detect_leaks=1", FMN_STRICT_CHECKS="1")
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="mix-fuzz-", dir=a.keep or os.environ.get("TMPDIR")); n = dict.fromkeys(["ok", "bad", "skip", "late"], 0); ran = 0
    with cf.ThreadPoolExecutor(a.j) as ex:
        for rs in ex.map(lambda s: one(a, env, tmp, s), range(lo, hi + 1)):
            ran += all(k not in ("late", "skip") for k, _ in rs)
            for k, m in rs:
                n[k] += 1
                if k in ("bad", "skip"): print(k.upper() + " " + m.replace("\n", " | "), flush=True)
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    print("mixfuzz: %d programs, %d runs ok, %d failures, %d skipped, %d not reached; %d s" % (ran, n["ok"], n["bad"], n["skip"], n["late"], time.time() - a.t0)); return 1 if n["bad"] else 0


if __name__ == "__main__": sys.exit(main())
