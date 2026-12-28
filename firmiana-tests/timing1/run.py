#!/usr/bin/env python3
"""run.py [--compiler FIRMIANA] [--only translate,haskell,single,selfhosted,splits,variants]: TIMING-1.
The input is the translation of this tree. FIRMIANA is the Haskell compiler built from this tree (the nq job's build step:
nq/bin/timing1-elm). Tables: W/results/timing1/TIMING-1.md; the pass rows of every run are in it, raw figures in raw.json.
Every command runs as systemd-run --user --scope -p MemoryMax=10G -p MemorySwapMax=0 -- /usr/bin/time timeout N."""
import argparse, glob, hashlib, json, os, re, shutil, subprocess, sys, types

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
W = os.path.dirname(ROOT)
for d in ("firmiana-tests/t5", "firmiana-tools/t5/check", "firmiana-tools/t5"):
    sys.path.insert(0, os.path.join(ROOT, d))
sys.path.insert(0, HERE)
import e1build, kernels, fixedpoint_gate

WORK = os.environ.get("S") or os.path.expanduser("~/claude-tmp/timing1-work")
OUT = os.path.join(W, "results", "timing1")
RUNTIME = os.path.join(ROOT, "runtime")
S1 = os.path.join(WORK, "s1")
ASSETS = os.path.join(WORK, "t5_assets.c")
CFILE = os.path.join(WORK, "emit-haskell-1", "project", "firmiana-e1.c")
LIBS = ["-lm", "-lpthread", "-lz", "-lcurl"]
RAW = {}
H = None


def save():
    json.dump(RAW, open(os.path.join(OUT, "raw.json"), "w"), indent=1)


def timed(name, cmd, cwd, env=None, limit=7200, peak=False):
    log = os.path.join(WORK, "log", name + ".log")
    if peak:        # the scope's high-water mark: all the processes that run at once (page cache included)
        cmd = ["sh", "-c", 'm=$1; shift; "$@"; rc=$?; cat /sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)/memory.peak > "$m"; exit $rc',
               "sh", log + ".cgpeak"] + cmd
        if os.path.exists(log + ".cgpeak"): os.remove(log + ".cgpeak")
    rc, cpu, mb, wall = e1build.timed(cmd, cwd, env or dict(os.environ), log, limit)
    r = {"exit": rc, "wall_s": wall, "cpu_s": cpu, "peak_mb": mb}
    if peak and os.path.exists(log + ".cgpeak"): r["cgroup_mb"] = int(open(log + ".cgpeak").read()) >> 20
    RAW[name] = r; save()
    print("%-30s exit %d  wall %.1f s  CPU %.1f s  peak %d MB" % (name, rc, wall, cpu, mb), flush=True)
    if rc: print(open(log, errors="replace").read()[-3000:], flush=True)
    return r


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""): h.update(block)
    return h.hexdigest()


def translate():
    hie, t5 = fixedpoint_gate.build(types.SimpleNamespace(hie=None, t5=None), os.path.join(WORK, "build"))
    assert hie, "the HIE or t5 build failed"
    subprocess.run([sys.executable, os.path.join(ROOT, "firmiana-tests", "t5", "e1build.py"), "--compiler", H, "--t5", t5, "--hie", hie,
                    "--work", S1, "--to", "translate"], check=True)
    r = timed("assets", [sys.executable, "-c", "import sys; sys.path.insert(0, sys.argv[1]); import assets; assets.make(*sys.argv[2:])",
                         os.path.join(ROOT, "firmiana-tools", "t5"), H, ASSETS, os.path.join(WORK, "assets")], ROOT)
    assert not r["exit"], "assets failed"


def emit(label, compiler, run, timings):
    """the compiler writes the C of the translated compiler, from a fresh project and package home"""
    name = "emit-%s-%d" % (label, run)
    d = os.path.join(WORK, name); os.makedirs(d, exist_ok=True)
    project = kernels.project(os.path.join(d, "project"), [os.path.join(S1, "translated"), os.path.join(S1, "lib")])
    env = dict(os.environ, FIRMIANA_SELFHOST="1", ELM_HOME=kernels.home(d))
    for k in ("FIRMIANA_HOME", "FIRMIANA_TIMINGS"): env.pop(k, None)
    if timings: env["FIRMIANA_TIMINGS"] = "1"
    cmd = [compiler, "make", "src/Terminal/SelfMain.fmn", "--output=firmiana-e1.c"]
    if compiler == H: cmd += ["+RTS", "-xn", "-A16m", "-M9g", "-RTS"]
    r = timed(name, cmd, project, env)
    if not r["exit"]:
        c = os.path.join(project, "firmiana-e1.c")
        r["sha256"], r["bytes"] = sha(c), os.path.getsize(c)
    if timings:
        text = open(os.path.join(WORK, "log", name + ".log"), errors="replace").read()
        r["passes"] = re.findall(r"FIRMIANA_TIMINGS: wall_ms=(\S+) alloc_mb=(\S+) n=(\d+) ([^\r\n]+)", text)
    save()


def kernel_objects(label, cc, flags):
    d = os.path.join(WORK, "obj-" + label); os.makedirs(d, exist_ok=True)
    objs = []
    for src in kernels.sources() + [ASSETS]:
        o = os.path.join(d, os.path.basename(src)[:-2] + ".o")
        timed("aux-%s-%s" % (label, os.path.basename(src)[:-2]), [cc, "-w", "-I" + RUNTIME] + flags + ["-c", src, "-o", o], d)
        objs.append(o)
    return objs


def single():
    """today's build: one file, gcc -O1"""
    d = os.path.join(WORK, "bin-single-O1"); os.makedirs(d, exist_ok=True)
    flags = ["-O1", "-ffp-contract=off"]
    o = os.path.join(d, "firmiana-e1.o")
    timed("build-single-gccO1", ["gcc", "-w", "-I" + RUNTIME] + flags + ["-c", CFILE, "-o", o], d, peak=True)
    timed("link-single-gccO1", ["gcc", o] + kernel_objects("gccO1", "gcc", flags) + ["-o", "firmiana-e1"] + LIBS, d)


def split_build(cc, opt, parts):
    """the C in `parts` files, compiled 8 at a time"""
    key = "split%d-%s%s" % (parts, cc, opt[1:])
    d = os.path.join(WORK, "bin-" + key); os.makedirs(d, exist_ok=True)
    flags = [opt, "-ffp-contract=off"]
    pre = os.path.join(d, "all.i")
    timed(key + "-preprocess", [cc, "-E", "-w", "-I" + RUNTIME] + flags + [CFILE, "-o", pre], d)
    for old in glob.glob(os.path.join(d, "part*")): os.remove(old)
    timed(key + "-split", [sys.executable, os.path.join(HERE, "split.py"), pre, str(parts), d], d)
    command = 'printf "%%s\\n" part*.c | xargs -P 8 -I F %s %s -w -c F -o F.o' % (cc, " ".join(flags))
    r = timed("build-" + key, ["sh", "-c", command], d, peak=True)
    if not r["exit"]:
        objs = sorted(glob.glob(os.path.join(d, "part*.c.o"))) + kernel_objects(cc + opt[1:], cc, flags)
        timed("link-" + key, [cc] + objs + ["-o", "firmiana-e1"] + LIBS, d)


def binary(key):
    path = os.path.join(WORK, "bin-" + key, "firmiana-e1")
    return path if os.path.exists(path) else None


def haskell():
    for run in (1, 2): emit("haskell", H, run, True)


def selfhosted():
    e = binary("single-O1")
    assert e, "no one-file binary"
    for run in (1, 2): emit("selfhosted", e, run, True)


def splits():
    split_build("clang", "-O2", 32)
    split_build("gcc", "-O2", 64)


VARIANTS = [("one file, gcc -O1", "single-O1"), ("32 files, gcc -O1", "split32-gccO1"), ("32 files, gcc -O2", "split32-gccO2")]


def variants():
    split_build("gcc", "-O1", 32)
    split_build("gcc", "-O2", 32)
    for run in (1, 2):                                  # in turn, so that a drift of the machine falls on all alike
        for _, key in VARIANTS:
            if binary(key): emit("with-" + key, binary(key), run, False)


def report():
    def two(prefix, field):
        rs = [RAW.get("%s-%d" % (prefix, i)) for i in (1, 2)]
        return ", ".join("-" if r is None else "exit %d" % r["exit"] if r["exit"] else str(r.get(field, "-")) for r in rs)

    lines = ["# TIMING-1: the compiler writing its own C (input: the translation of this tree). Two runs per figure.", "",
             "## With FIRMIANA_TIMINGS=1", "", "| compiler | wall s | CPU s | peak MB |", "|---|--:|--:|--:|"]
    for label, text in (("haskell", "Haskell"), ("selfhosted", "self-hosted, one file gcc -O1")):
        lines.append("| %s | %s | %s | %s |" % (text, two("emit-" + label, "wall_s"), two("emit-" + label, "cpu_s"), two("emit-" + label, "peak_mb")))
    for label, text in (("haskell", "Haskell"), ("selfhosted", "self-hosted")):
        a, b = (RAW.get("emit-%s-%d" % (label, i), {}).get("passes", []) for i in (1, 2))
        other = {name: ms for ms, _, _, name in b}
        lines += ["", "## Passes, %s (run 1, run 2)" % text, "", "| pass | wall ms | alloc MB | calls |", "|---|--:|--:|--:|"]
        lines += ["| %s | %s, %s | %s | %s |" % (name, ms, other.get(name, "-"), mb, n) for ms, mb, n, name in a]
    lines += ["", "## Builds", "", "| build | wall s | CPU s | largest MB | total MB |", "|---|--:|--:|--:|--:|"]
    for k, r in RAW.items():
        if k.startswith("build-"):
            lines.append("| %s | %s | %s | %d | %s |" % (k[6:], r["wall_s"] if not r["exit"] else "exit %d" % r["exit"], r["cpu_s"], r["peak_mb"], r.get("cgroup_mb", "-")))
    lines += ["", "## Writing the C with the self-hosted compiler built three ways (switch off)", "",
              "| built as | wall s | CPU s | peak MB |", "|---|--:|--:|--:|"]
    for text, key in VARIANTS:
        lines.append("| %s | %s | %s | %s |" % (text, two("emit-with-" + key, "wall_s"), two("emit-with-" + key, "cpu_s"), two("emit-with-" + key, "peak_mb")))
    hashes = {r["sha256"] for r in RAW.values() if "sha256" in r}
    lines += ["", "C equal in all runs: %s." % ("yes" if len(hashes) == 1 else "no, %d different" % len(hashes))]
    open(os.path.join(OUT, "TIMING-1.md"), "w").write("\n".join(lines) + "\n")


STEPS = [("translate", translate), ("haskell", haskell), ("single", single), ("selfhosted", selfhosted), ("splits", splits), ("variants", variants)]


def main():
    global H
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", default=os.path.join(W, "ficcus-haskell-compiler", "nq", "bin", "timing1-elm"))
    ap.add_argument("--only", default=",".join(n for n, _ in STEPS))
    a = ap.parse_args()
    H = os.path.abspath(a.compiler)
    only = a.only.split(",")
    for d in (WORK, os.path.join(WORK, "log"), OUT): os.makedirs(d, exist_ok=True)
    if not os.path.exists(H): sys.exit("timing1: missing " + H)
    if "translate" not in only and os.path.exists(os.path.join(OUT, "raw.json")):
        RAW.update(json.load(open(os.path.join(OUT, "raw.json"))))
    bad = 0
    for name, step in STEPS:
        if name not in only: continue
        print("== %s" % name, flush=True)
        try:
            step()
        except Exception:
            import traceback; traceback.print_exc()
            bad += 1
            if name == "translate": break
        report()
    bad += sum(1 for r in RAW.values() if r["exit"])
    print("timing1: %d failures; tables in %s" % (bad, os.path.join(OUT, "TIMING-1.md")))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
