#!/usr/bin/env python3
"""STACK-MSG (docs/notes/STACK-MSG.md): a program that runs out of stack says so and ends with 1; every other fault is the crash it was.

  run.py --elm COMPILER --elm-home DIR [--only linux|windows] [--part probes,programs,gui] [--keep]

probe.c: the faults against runtime/fmn_stack.h, with gcc, clang and tcc. src/: Firmiana programs that recurse without end, or read a null
pointer, on the program thread (DeepSt, DeepMt), on a worker (DeepMt) and on a GUI host's thread (DeepRx with host.c). Windows: the same
under Wine (SKIP without Wine or llvm-mingw). A compiler built before fmn_stack.h gets this tree's runtime through splice.py."""
import argparse, json, os, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
sys.path.append(os.path.dirname(HERE))
import nocore, splice
nocore.limit()
RUNTIME = os.path.join(splice.REPO, "runtime")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
TEXT, HINT = b"This program ran out of stack", b"--optimize"
MESSAGE, CRASH, FINE = "message", "crash", "fine"
STD = ["-std=c99", "-ffp-contract=off"]
WARN = ["-pedantic", "-Wall", "-Wextra", "-Werror", "-Wno-unused-function"]
total = failed = 0


def check(name, ok, detail=""):
    global total, failed
    total += 1; failed += not ok
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else "  " + str(detail)[-700:]), flush=True)


def sh(args, **kw):
    r = subprocess.run(args, capture_output=True, **kw)
    if r.returncode != 0: raise SystemExit("stackmsg: %s\n%s" % (" ".join(args), (r.stdout + r.stderr).decode(errors="replace")[-3000:]))


def run(cmd, env=None, pre=""):
    e = dict(os.environ, **(env or {}))
    r = subprocess.run(CAP + ["timeout", "120", "sh", "-c", pre + '"$@"; exit $?', "sh"] + cmd, env=e, capture_output=True)
    return r.returncode, r.stdout, r.stderr


def judge(name, got, want, hint=False, windows=False, after=False):
    code, out, err = got
    said = err.count(TEXT)
    if want == MESSAGE: ok = code == 1 and said == 1 and (HINT in err) == hint
    elif want == FINE: ok = code == 0 and said == 0
    else: ok = said == 0 and (code not in ((0, 124) if after else (0, 1, 124)) if windows else code == 139)      # after: Wine ends a stack overflow that nobody handles with 1
    check("%s: %s" % (name, want), ok, "exit %d, %r, %r" % (code, out[-200:], err[-400:]))


def jobs(js):                                                 # two at a time
    with ThreadPoolExecutor(2) as ex:
        for (name, _, want, kw), got in zip(js, ex.map(lambda j: run(*j[1]), js)): judge(name, got, want, **kw)


def probes(work):
    P = os.path.join(HERE, "probe.c")
    js = []
    def add(name, cc, modes, env=None, pre="", **kw):
        exe = os.path.join(work, "probe-" + name)
        sh(cc + ["-I", RUNTIME, P, "-o", exe, "-lm", "-lpthread"])
        for m, want in modes: js.append(("probe %s %s" % (name, m), ([exe] + m.split(), env, pre), want, dict(kw, hint=kw.get("hint", False) and want == MESSAGE)))
    every = [("none", FINE), ("deep", MESSAGE), ("wide", MESSAGE), ("null", CRASH), ("wild", CRASH), ("prot", CRASH), ("kill", CRASH), ("shim-null", CRASH),
             ("shim-deep", CRASH), ("deep handler", CRASH)]
    for name, cc in (("gcc", ["gcc", "-O2"]), ("gcc-O0", ["gcc", "-O0"]), ("clang", ["clang", "-O2"]), ("tcc", ["tcc"])):
        if shutil.which(cc[0]): add(name, cc + STD + (["-Wno-infinite-recursion"] if name.startswith("gcc") else []) + (WARN if name != "tcc" else []), every)
    g = ["gcc", "-O2"] + STD
    add("dev", g + ["-DFMN_DEV"], [("deep", MESSAGE), ("null", CRASH)], hint=True)
    add("1mb", g + ["-DFMN_STACK_MB=1"], [("deep", MESSAGE), ("wide", MESSAGE), ("null", CRASH)])
    add("first-thread", g + ["-DFMN_NO_BIG_STACK"], [("deep", MESSAGE), ("wide", MESSAGE), ("null", CRASH)], pre="ulimit -s 8192; ")
    add("off", g + ["-DFMN_NO_STACK_MSG", "-D_GNU_SOURCE"], [("deep", CRASH)])
    jobs(js)
    exe = os.path.join(work, "probe-asan")
    sh(["gcc", "-O1", "-g", "-fsanitize=address", "-DFMN_NO_POOL", "-D_GNU_SOURCE"] + STD + ["-I", RUNTIME, P, "-o", exe, "-lm", "-lpthread"])
    for m, word in (("deep", b"stack-overflow"), ("null", b"SEGV")):
        code, _, err = run([exe, m])
        check("probe asan %s: ASan's report" % m, code == 1 and word in err and TEXT not in err, err[-400:])


def programs(a, work, env):
    """the C of DeepSt and DeepMt; a function that compiles one"""
    proj = os.path.join(work, "p")
    if not os.path.isdir(proj):
        os.makedirs(proj); shutil.copytree(os.path.join(HERE, "src"), proj + "/src"); shutil.copy(os.path.join(HERE, "elm.json"), proj)
        os.remove(proj + "/src/DeepRx.fmn")
        for n in ("DeepSt", "DeepMt"):
            sh([a.elm, "make", "src/%s.fmn" % n, "--output=%s.c" % n, "+RTS", "-M6g", "-RTS"], cwd=proj, env=env)
            t = splice.splice(open(proj + "/%s.c" % n, encoding="utf-8").read()); open(proj + "/%s.c" % n, "w", encoding="utf-8").write(t)
    def cc(n, name, cmd, link=("-lm", "-lpthread")):
        exe = os.path.join(proj, name)
        sh(cmd + ["-w", "-I", RUNTIME, n + ".c", os.path.join(HERE, "shim.c"), "-o", exe] + list(link), cwd=proj)
        return exe
    return cc


def gui(a, work, env, target, cc, link):
    """DeepRx.gui with host.c as the GUI host's library (as firmiana-tests/win/loopcases.py, reactor)"""
    pre = os.path.join(work, "prefix-" + target); firmiana = pre + "/bin/fmn"
    nat = pre + "/share/firmiana/gui-native" + ("-win64" if target == "win64" else "")
    os.makedirs(pre + "/bin"); os.makedirs(nat); shutil.copy2(a.elm, firmiana)
    shutil.copy(os.path.join(RUNTIME, "fmn_host.h"), nat); open(nat + "/link.txt", "w").write("{dir}/libfmngui.a %s\n" % link)
    obj = os.path.join(work, target + ".o")
    sh([cc, "-std=gnu99", "-O2", "-w", "-I" + RUNTIME, "-c", os.path.join(HERE, "host.c"), "-o", obj] + ([] if target == "win64" else ["-fPIE"]))
    sh([os.path.join(os.path.dirname(cc), "llvm-ar") if target == "win64" else "ar", "rcs", nat + "/libfmngui.a", obj])
    open(pre + "/share/firmiana/gui-host", "w").write("not used\n")
    proj = os.path.join(work, "g-" + target); os.makedirs(proj + "/src"); os.makedirs(proj + "/c")
    shutil.copy(os.path.join(HERE, "src", "DeepRx.fmn"), proj + "/src"); shutil.copy(os.path.join(HERE, "shim.c"), proj + "/c")
    ej = json.load(open(os.path.join(HERE, "..", "hostrx", "ffi", "elm.json"))); ej["firmiana"] = {"c-ffi": {"sources": ["c/shim.c"], "include-dirs": [RUNTIME]}}
    json.dump(ej, open(proj + "/elm.json", "w"))
    wrap = os.path.join(HERE, "bin", os.path.basename(cc))
    sh([firmiana, "make", "src/DeepRx.fmn", "--output=rx.gui", "--target=" + target, "--cc=" + wrap, "+RTS", "-M6g", "-RTS"], cwd=proj, env=env)
    return proj + ("/rx.exe" if target == "win64" else "/rx.gui")


ST = [("0", FINE), ("1", MESSAGE), ("2", CRASH), ("3", CRASH)]
MT = ST + [("11", MESSAGE), ("12", CRASH)]
RX = [({"SM_MODE": "0"}, FINE), ({"SM_MODE": "1"}, MESSAGE), ({"SM_MODE": "2"}, CRASH), ({"SM_MODE": "1", "SM_THREAD": "1"}, MESSAGE),
      ({"SM_MODE": "2", "SM_THREAD": "1"}, CRASH), ({"SM_MODE": "0", "SM_AFTER": "1"}, CRASH)]


def linux(a, work, env):
    if "probes" in a.part: probes(work)
    cc = programs(a, work, env) if "programs" in a.part else None
    js = []
    for name, cmd in (("gcc", ["gcc", "-O2"]), ("gcc-O0", ["gcc", "-O0"]), ("clang", ["clang", "-O2"]), ("tcc", ["tcc"])):
        if not shutil.which(cmd[0]) or cc is None: continue
        for n, modes in (("DeepSt", ST), ("DeepMt", MT)):
            if n == "DeepMt" and name == "tcc": modes = [("0", FINE), ("1", MESSAGE), ("2", CRASH)]      # no thread local storage: no workers
            exe = cc(n, "%s-%s" % (n, name), cmd + STD)
            js += [("%s %s mode %s" % (n, name, m), ([exe], {"SM_MODE": m, "FMN_WORKERS": "2"}), w, {}) for m, w in modes]
    if "gui" in a.part:
        rx = gui(a, work, env, "native", "gcc", "-lm -lpthread")
        js += [("DeepRx %s" % " ".join("%s=%s" % kv for kv in e.items()), ([rx], e, "ulimit -s 8192; "), w, {}) for e, w in RX]
    jobs(js)


def windows(a, work, env):
    mingw = os.path.realpath(os.path.join(os.environ.get("FIRMIANA_MINGW") or os.path.join(splice.REPO, "..", "tools", "llvm-mingw-20261202"), "bin")) + "/x86_64-w64-mingw32-clang"
    if not os.path.isfile(mingw) or not shutil.which("wine"): print("stackmsg: SKIP Windows (no Wine or llvm-mingw)"); return
    wenv = {"WINEPREFIX": os.path.join(work, "wine"), "WINEDEBUG": "-all", "WINEDLLOVERRIDES": "mscoree,mshtml=;winedbg.exe=d"}      # no debugger of its own on a crash: it hangs here
    kw = {"windows": True}
    js = []
    for name, more in () if "probes" not in a.part else (("O2", ["-O2"]), ("dev", ["-O0", "-DFMN_DEV"]), ("1mb", ["-O2", "-DFMN_STACK_MB=1"])):
        exe = os.path.join(work, "probe-%s.exe" % name)
        sh([mingw] + STD + more + ["-w", "-I", RUNTIME, os.path.join(HERE, "probe.c"), "-o", exe, "-static"])
        for m, w in (("none", FINE), ("deep", MESSAGE), ("wide", MESSAGE), ("null", CRASH), ("abort", CRASH)):
            js.append(("windows probe %s %s" % (name, m), (["wine", exe, m], wenv), w, dict(kw, hint=name == "dev" and w == MESSAGE)))
    cc = programs(a, work, env) if "programs" in a.part else None
    for n, modes in (("DeepSt", ST), ("DeepMt", MT)) if cc else ():
        exe = cc(n, n + ".exe", [mingw, "-O2"] + STD, ["-static", "-lpthread", "-lws2_32"])
        js += [("windows %s mode %s" % (n, m), (["wine", exe], dict(wenv, SM_MODE=m, FMN_WORKERS="2")), w, kw) for m, w in modes]
    if "gui" in a.part:
        rx = gui(a, work, env, "win64", mingw, "-lws2_32")
        js += [("windows DeepRx %s" % " ".join("%s=%s" % kv for kv in e.items()), (["wine", rx], dict(wenv, **e)), w, dict(kw, after="SM_AFTER" in e)) for e, w in RX]
    try:
        run(["wineboot", "-i"], wenv)
        jobs(js)
    finally: subprocess.run(["wineserver", "-k"], env=dict(os.environ, **wenv), capture_output=True)      # this prefix's server only


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only"); ap.add_argument("--part", default="probes,programs,gui", help="probes, programs, gui"); ap.add_argument("--keep", action="store_true")
    a = ap.parse_args(); a.elm = os.path.abspath(a.elm); home = os.path.abspath(a.elm_home)
    if os.path.basename(home) == "0.19.3": home = os.path.dirname(home)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    work = tempfile.mkdtemp(prefix="stackmsg.", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    try:
        if a.only != "windows": linux(a, work, env)
        if a.only != "linux": windows(a, work, env)
    finally:
        if a.keep: print("kept", work)
        else: shutil.rmtree(work, ignore_errors=True)
    print("stackmsg: %d checks, %d failed" % (total, failed))
    return 1 if failed else 0


if __name__ == "__main__": sys.exit(main())
