"""loopcases.py -- WIN-B (docs/notes/WIN-B.md): the cases of the Windows kit that need the event loop, a stdin, host threads or the workers.

Used by kit.py (`add_all`). Each program is built with `fmn make --target=win64`, its C shims through the "c-ffi" settings. The
expected output is what a Linux build of the same C prints in the same run (stdout and stderr in one file, and the exit code); the Linux
side of every reused case has its own expected file in its own gate step. runcase.exe runs the Windows side (runcase.c). The cases are those of
firmiana-tests/io, ffi, t1a, t1c2, t1c3, t1c4, effects2 and effects3 that have no Linux-only part, and cases/ here. `full`: all of them (kit.py --full),
else a choice that covers each item of WIN-B (the gate step win)."""
import glob, json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
RUNTIME = os.path.join(os.path.dirname(TESTS), "runtime")
sys.path[:0] = [os.path.join(TESTS, "io"), os.path.join(TESTS, "attach")]
import run as io  # noqa: E402
import fscases  # noqa: E402

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
# cases of firmiana-tests/io: stdin from a file, a pipe (in pieces, late, held open), NUL and closed; the FMN_TIME rules; input ports
IO_GATE = ["ioc-lines", "ioc-lines-pipe", "ioc-closed", "ioc-devnull", "ioc-empty-pipe", "ioc-exit-pending", "ioc-kill", "ioc-kill-race",
           "ioc-large-pipe", "ioc-large-all", "ioc-mixed", "ioc-tick", "ioc-time-input", "ioc-time-timeout", "ioc-utf8", "ioc-worker",
           "ioc-elm-filter", "ioc-elm-filter-large", "ioh-interact", "ioh-prompt"]
IO_FULL = ["ioc-elm-filter-bad", "ioc-empty", "ioc-kill-worker", "ioc-lines-crlf-end", "ioc-queue", "ioh-guide-1", "ioh-guide-2", "ioh-guide-2-eof",
           "ioh-guide-3", "ioh-interact-closed", "ioh-interact-empty", "ioh-interact-large", "ioh-interact-null", "ioh-interact-pipe", "ioh-interact-utf8",
           "ioh-lines", "ioh-lines-closed", "ioh-lines-empty", "ioh-lines-final-newline", "ioh-lines-large", "ioh-lines-utf8", "ioh-prompt-empty",
           "ioh-prompt-utf8", "io-exit0", "io-exit-worker", "io-fail", "io-fizzbuzz", "io-pending", "io-streams", "iob-elm-exit-batch", "iob-elm-exit-string"]
# firmiana-tests/ffi with fixture.c: pure externs, extern tasks, asynchronous ones completed by threads, the refusals at run time
FFI_GATE = ["ffi-int", "ffi-float", "ffi-string-result", "ffib-vec-result", "ffid-bytes", "ffi-task-ok", "ffie2-async-thread", "ffie2-async-many",
            "ffie2-async-kill", "ffie2-async-exit", "ffie2-async-thread-send", "ffit1c3-worker-send", "ffic-time-race", "ffihold-free-thread"]
FFI_FULL = ["ffi-bool", "ffi-borrow-rc", "ffi-char", "ffi-discard", "ffi-float32", "ffi-hof-string", "ffi-modules", "ffi-nested", "ffi-partial",
            "ffi-scalar-edge", "ffi-sized", "ffi-string-arg", "ffi-string-repair", "ffib-maybe", "ffib-tuple", "ffib-vec-arg", "ffib-vec-big", "ffid-bytes-task",
            "ffi-task-attempt", "ffi-task-chain", "ffi-task-fail", "ffi-task-never", "ffi-task-novalue", "ffie2-async-conc", "ffie2-async-later",
            "ffie2-async-now", "ffihold-free", "ffihold-real", "ffir2-thread-build", "ffit1c3-worker-cancel"]
# Concurrent's workers: (directory, program, the lines are sorted, in the gate)
MT = [("t1a", "T1aOrder", 1, 1), ("t1a", "T1aMailbox", 1, 1), ("t1a", "T1aKill", 1, 1), ("t1a", "T1aFailed", 0, 0), ("t1a", "T1aDeadlock", 1, 1), ("t1a", "T1aMany", 0, 1),
      ("t1a", "T1aChannel", 0, 1), ("t1a", "T1aChanDrop", 0, 0), ("t1a", "T1aWithin", 0, 1), ("t1a", "T1aOwner", 0, 0), ("t1c2", "T1c2Lazy", 1, 1),
      ("t1c2", "T1c2Move", 1, 0), ("t1c3", "T1c3Elm", 0, 1), ("t1c3", "T1c3Lazy", 0, 1), ("t1c3", "T1c3Spread", 0, 0), ("t1c3", "T1c3Work", 0, 1)]
VT = {"FMN_TIME": "1700000000000", "TZ": "UTC"}
E2_GATE = [("E2Sleep", VT), ("E2Ports", VT)]
E2_FULL = [("E2Perform", {}), ("E2Order", {}), ("E2Tasks", {}), ("E2Time", VT), ("E2Random", VT), ("E2Seed", {"FMN_SEED": "7"}), ("E2Teardown", VT)]
E3_GATE = [("E3FlagsMaybe", {"FMN_FLAGS": "5"})]
E3_FULL = [("E3FlagsValue", {"FMN_FLAGS": '{"b":[1,{"c":null}],"a":1.5,"2":true}'}), ("X2ArrayPortOut", {}), ("R3FlagsList", {"FMN_FLAGS": "[]"})]


def spec_of(src):
    p = os.path.join(src, "case.json")
    return json.load(open(p)) if os.path.exists(p) else {}


def sh(cmd, **kw):
    p = subprocess.run(cmd, capture_output=True, **kw)
    if p.returncode != 0:
        sys.exit("failed: %s\n%s" % (" ".join(cmd), (p.stdout + p.stderr).decode("utf-8", "replace")[-3000:]))


def add_all(kit, work, elm, mingw, env, register, full=False, only=None):
    """builds every case into `kit` and registers it: register(name, exit code)"""
    for d in ("cases", "out"):
        os.makedirs(os.path.join(kit, d), exist_ok=True)
    sh([mingw, "-std=gnu99", "-O2", os.path.join(HERE, "runcase.c"), "-o", os.path.join(kit, "runcase.exe"), "-static", "-ladvapi32"])

    def want(name):
        return only is None or name in only

    def settings(proj, shims):
        for f in shims:
            os.makedirs(proj + "/c", exist_ok=True)
            shutil.copy(f, proj + "/c")
        ej = json.load(open(proj + "/elm.json"))
        ej["firmiana"] = {"c-ffi": {"sources": ["c/" + os.path.basename(f) for f in shims], "include-dirs": [RUNTIME]}}
        json.dump(ej, open(proj + "/elm.json", "w"))

    def build(proj, main, name, shims=(), cc=None):
        """(Windows executable, Linux executable) of one program, both from the C of the Windows build"""
        text = "".join(open(f, encoding="utf-8").read() for f in glob.glob(proj + "/src/**/*.*", recursive=True) if f.endswith((".fmn", ".elm")))
        # not a development build: --optimize, which refuses Debug, or --debug
        sh([elm, "make", main, "--debug" if "Debug." in text else "--optimize", "--output=" + name, "--target=win64", "--cc=" + (cc or mingw), "+RTS", "-M6g", "-RTS"], cwd=proj, env=env)
        lin = os.path.join(proj, name + ".linux")
        sh(["gcc", "-std=c99", "-ffp-contract=off", "-O2", "-w", "-I" + RUNTIME, os.path.join(proj, "elm-stuff", "firmiana-native", name + ".exe.c")] + list(shims)
           + ["-o", lin, "-lm", "-lpthread"])
        return os.path.join(proj, name + ".exe"), lin

    def case(name, built, spec, sort=False):
        """one run of a built program: the Linux side now, the files of the Windows side"""
        exe, lin = built
        target = os.path.join(kit, "exe", os.path.basename(exe))
        if not os.path.exists(target):
            shutil.copy(exe, target)
        via, data, s = io.stdin_of(spec, work)
        limit = spec.get("timeout", 60)
        got = io.run(CAP + [lin], work, io.env_of(spec), merged=True, stdin=(via, data, s), limit=limit)
        if got is None:
            sys.exit("%s on Linux: more than %d s" % (name, limit))
        out, code = got[0].encode(), got[2]
        if "exit" in spec and code != spec["exit"]:
            sys.exit("%s on Linux: exit %d, expected %d\n%s" % (name, code, spec["exit"], got[0][-800:]))
        if sort:
            out = b"".join(l + b"\n" for l in sorted(out.split(b"\n")[:-1] if out.endswith(b"\n") else out.split(b"\n")))
        open(os.path.join(kit, "expected", name + ".out"), "wb").write(out)
        t = ["exe exe\\%s" % os.path.basename(exe), "timeout %d" % (2 * limit)] + ["env %s=%s" % kv for kv in spec.get("env", {}).items()]
        if via == "file":
            data = open(data, "rb").read()
        if via == "pipe" and "FMN_TIME" in spec.get("env", {}):      # as io.run: the input is there before the program starts
            via = "filled"
        t.append("stdin " + via)
        if via not in ("null", "closed"):
            open(os.path.join(kit, "cases", name + ".in"), "wb").write(data)
            if s.get("chunk"): t.append("chunk %d" % s["chunk"])
            t.append("delay %d" % round(1000 * s.get("delay", 0.02)))
            t.append("pre %d" % round(1000 * s.get("pre", 0)))
        if sort: t.append("sort")
        open(os.path.join(kit, "cases", name + ".txt"), "w").write("\n".join(t) + "\n")
        register(name, code)

    def program(name, src, spec, shims=(), cc=None):
        proj = os.path.join(work, "l_" + name)
        io.setup(src, proj, deps=spec.get("deps", ()))
        ej = json.load(open(proj + "/elm.json"))
        for d in ej["dependencies"]["direct"]: ej["dependencies"]["indirect"].pop(d, None)
        json.dump(ej, open(proj + "/elm.json", "w"))
        if shims: settings(proj, shims)
        return build(proj, io.main_file(proj), name, shims, cc)

    def one(name, src, shims=(), extra=None, cc=None):
        spec = dict(spec_of(src), **(extra or {}))
        case(name, program(name, src, spec, shims, cc), spec)

    fscases.add_all(kit, work, want, program, one, mingw, register)      # WIN-C
    cases = os.path.join(HERE, "cases")
    if want("win-watch"): one("win-watch", os.path.join(cases, "win-watch"), [os.path.join(cases, "win-watch", "shim.c")])
    if want("win-reactor"): reactor(kit, work, elm, mingw, env, case, settings)
    for n in IO_GATE + (IO_FULL if full else []):
        if want(n): one(n, os.path.join(TESTS, "io", "cases", n))
    for n in FFI_GATE + (FFI_FULL if full else []):
        if want(n): one(n, os.path.join(TESTS, "ffi", "cases", n), [os.path.join(TESTS, "ffi", "fixture", "fixture.c")])

    proj = os.path.join(work, "l_mt")
    os.makedirs(proj)
    shutil.copy(os.path.join(TESTS, "t1a", "elm.json"), proj)
    for d in ("t1a", "t1c2", "t1c3"): shutil.copytree(os.path.join(TESTS, d, "src"), proj + "/src", dirs_exist_ok=True)
    for _, n, sort, gate in MT:
        if not (gate or full) or not want(n): continue
        built = build(proj, "src/%s.fmn" % n, n)
        for w in ("0", "2", "8") if full else ("2", "8"):
            case("%s.w%s" % (n, w), built, {"env": {"FMN_WORKERS": w}, "timeout": 120}, bool(sort))

    for d, progs in (("effects2", E2_GATE + (E2_FULL if full else [])), ("effects3", E3_GATE + (E3_FULL if full else []))):
        proj = os.path.join(work, "l_" + d)
        os.makedirs(proj)
        shutil.copy(os.path.join(TESTS, d, "elm.json"), proj)
        shutil.copytree(os.path.join(TESTS, d, "src"), proj + "/src")
        for n, e in progs:
            if want(n): case(n, build(proj, "src/%s.fmn" % n, n), {"env": e})


def reactor(kit, work, elm, mingw, env, case, settings):
    """win-reactor: a native .gui, linked on both systems with rxhost.c as the GUI host's library"""
    pre = os.path.join(work, "prefix")
    firmiana = os.path.join(pre, "bin", "fmn")
    os.makedirs(pre + "/bin")
    shutil.copy2(elm, firmiana)
    obj = os.path.join(work, "rxhost.o")
    for d, cc, link in (("gui-native", "gcc", "-lm -lpthread"), ("gui-native-win64", mingw, "-lws2_32")):
        nat = os.path.join(pre, "share", "firmiana", d)
        os.makedirs(nat)
        shutil.copy(os.path.join(RUNTIME, "fmn_host.h"), nat)
        open(nat + "/link.txt", "w").write("{dir}/libfmngui.a %s\n" % link)
        sh([cc, "-std=gnu99", "-O2", "-Wall", "-Wextra", "-Werror", "-I" + RUNTIME, "-c", os.path.join(HERE, "rxhost.c"), "-o", obj] + (["-fPIE"] if cc == "gcc" else []))
        sh([os.path.join(os.path.dirname(mingw), "llvm-ar") if cc == mingw else "ar", "rcs", nat + "/libfmngui.a", obj])
    open(os.path.join(pre, "share", "firmiana", "gui-host"), "w").write("not used\n")
    proj = os.path.join(work, "l_win-reactor")
    os.makedirs(proj + "/src")
    shutil.copy(os.path.join(HERE, "cases", "win-reactor", "Main.fmn"), proj + "/src")
    shutil.copy(os.path.join(TESTS, "hostrx", "ffi", "elm.json"), proj)
    settings(proj, [os.path.join(HERE, "cases", "win-watch", "shim.c")])
    e = dict(env, PATH=os.path.dirname(mingw) + os.pathsep + env.get("PATH", ""))
    for out, target in (("win-reactor-linux.gui", "native"), ("win-reactor.gui", "win64")):
        sh([firmiana, "make", "src/Main.fmn", "--optimize", "--output=" + out, "--target=" + target] + (["--cc=" + mingw] if target == "win64" else []) + ["+RTS", "-M6g", "-RTS"], cwd=proj, env=e)
    case("win-reactor", (proj + "/win-reactor.exe", proj + "/win-reactor-linux.gui"), {"exit": 0, "timeout": 60})
