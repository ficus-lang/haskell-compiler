#!/usr/bin/env python3
"""time.py: the cycles of the self-hosted compiler on its own source, STR-4 on against off (FIRMIANA_NO_STRGROW=1), over K code layouts.

  python3 bench/strgrow/time.py --bin elmficSTR4 --project P --elm-home H --work DIR [-k 6] [--rounds 2]

Both compilers are made by --bin from the same project (the translated compiler), by clang, one after another. A layout has 0 to 63 random bytes after each
function (as bench/layouts/build.py; the gaps depend on the file and the layout only). Every run compiles P to C; on and off alternate in random
order; the C must be the same in all runs. Prints the median over the layouts (the least of the rounds in each), the difference, the
spread. About 8 minutes for each compiler, then a minute for each run: 2 * K * rounds."""
import argparse, hashlib, json, os, random, re, shutil, statistics, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
CLANG = os.environ.get("CLANG", "/usr/bin/clang")
ap = argparse.ArgumentParser()
for o in ("bin", "project", "elm-home", "work"): ap.add_argument("--" + o, required=True)
ap.add_argument("-k", type=int, default=6); ap.add_argument("--rounds", type=int, default=2)
a = ap.parse_args(); W = os.path.abspath(a.work)
END = re.compile(r"^(\t\.size\t[\w.$]+, *\.(?:Lfunc_end\d+)?-[\w.$]+\n)", re.M)
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "1500"]
MAIN = "src/Terminal/SelfMain.fmn"
say = lambda *x: print(*x, flush=True)


def copies(d):       # a fresh project and home
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    for src, n in ((a.project, "project"), (a.elm_home, "home")): subprocess.run(["cp", "-a", "--reflink=auto", src, os.path.join(d, n)], check=True)
    shutil.rmtree(os.path.join(d, "project", "elm-stuff"), ignore_errors=True)
    env = dict(os.environ, ELM_HOME=os.path.join(d, "home"), FIRMIANA_SELFHOST="1"); env.pop("FIRMIANA_HOME", None); env.pop("FIRMIANA_NO_STRGROW", None)
    return os.path.join(d, "project"), env


def build(v):
    p, env = copies(os.path.join(W, v)); save = os.path.join(W, v, "save"); os.makedirs(save)
    env.update(SAVE=save, FIRMIANA_CC_JOBS="2", **({"FIRMIANA_NO_STRGROW": "1"} if v == "off" else {}))
    t = time.time(); r = subprocess.run([*CAP, a.bin, "make", MAIN, "--optimize", "--output=fmn", "--cc", os.path.join(HERE, "cc.py"), "+RTS", "-xn", "-A16m", "-M6g", "-RTS"], cwd=p, env=env, capture_output=True, text=True)
    if r.returncode or not os.path.exists(os.path.join(save, "link.json")): sys.exit("FAIL time.py: %s: %s" % (v, (r.stdout + r.stderr)[-800:]))
    n = layouts(v, save); shutil.rmtree(os.path.join(W, v))
    say("built %s: %d functions, %d layouts, %.0f s" % (v, n, a.k, time.time() - t))


def layouts(v, save):       # the programs W/v.0 .. W/v.(k-1) from the assembly (the compiler has removed the objects); the number of functions
    cwd, link = json.load(open(os.path.join(save, "link.json"))); out = link.index("-o") + 1; count = [0]
    files = {f[:-2].replace("%", "/"): os.path.join(save, f) for f in sorted(os.listdir(save)) if f.endswith(".s")}

    def assemble(o, k):
        text = open(files[o]).read(); rnd = random.Random("%s %d" % (os.path.basename(o), k)); to = files[o][:-2] + ".o"
        if k == 0: count[0] += len(END.findall(text))
        s = END.sub(lambda m: m[1] + "\t.skip %d,0xcc\n" % rnd.randrange(64), text) if k else text
        subprocess.run([CLANG, "-c", "-x", "assembler", "-", "-o", to], input=s, text=True, check=True)
        return to

    for k in range(a.k):
        with ThreadPoolExecutor(2) as pool: made = dict(zip(files, pool.map(lambda o: assemble(o, k), files)))
        args = [made.get(os.path.abspath(os.path.join(cwd, x)), x) for x in link]; args[out] = os.path.join(W, "%s.%d" % (v, k))
        subprocess.run([CLANG, *args], cwd=cwd, check=True)
    return count[0]


def run(v, k):
    p, env = copies(os.path.join(W, "run")); st = os.path.join(W, "stat")
    r = subprocess.run([*CAP, "perf", "stat", "-x,", "-o", st, "-e", "cycles:u,instructions:u", os.path.join(W, "%s.%d" % (v, k)), "make", MAIN, "--output=x.c"], cwd=p, env=env, capture_output=True, text=True)
    if r.returncode: sys.exit("FAIL time.py: run %s.%d: %s" % (v, k, (r.stdout + r.stderr)[-800:]))
    n = {l.split(",")[2].split(":")[0]: int(l.split(",")[0]) for l in open(st) if l[0].isdigit()}
    return n["cycles"], n["instructions"], hashlib.sha256(open(os.path.join(p, "x.c"), "rb").read()).hexdigest()


shutil.rmtree(W, ignore_errors=True); os.makedirs(W)
for v in ("off", "on"): build(v)
got = {}; hashes = set(); order = random.Random(4)
for _ in range(a.rounds):
    todo = [(v, k) for k in range(a.k) for v in ("off", "on")]; order.shuffle(todo)
    for v, k in todo:
        c, i, h = run(v, k); got.setdefault((v, k), []).append((c, i)); hashes.add(h)
        say("%s.%d cycles %.2f G instructions %.2f G" % (v, k, c / 1e9, i / 1e9))
best = {v: [min(c for c, _ in got[v, k]) for k in range(a.k)] for v in ("off", "on")}
ins = {v: statistics.median(i for k in range(a.k) for _, i in got[v, k]) for v in ("off", "on")}
m = {v: statistics.median(best[v]) for v in best}
for v in ("off", "on"): say("%-3s cycles median %.2f G, spread %.1f%%, instructions %.2f G" % (v, m[v] / 1e9, (max(best[v]) / min(best[v]) - 1) * 100, ins[v] / 1e9))
say("strgrow-time: on against off: cycles %+.2f%%, instructions %+.2f%%, %s" % ((m["on"] / m["off"] - 1) * 100, (ins["on"] / ins["off"] - 1) * 100, "the same C" if len(hashes) == 1 else "FAIL the C differs"))
shutil.rmtree(W, ignore_errors=True)
sys.exit(len(hashes) != 1)
