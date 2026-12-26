"""cffi.py -- the guide examples that have C (docs/guide/07-calling-c.md), for run.py.

Such an example directory holds Main.fmn, the shims in c/ and cffi.json: the {"firmiana": {"c-ffi": ...}} member that the chapter
tells the reader to put in elm.json.  Modes:
  exe    as a reader does it: no copy of fmn_ffi.h; the compiler sits in a kit layout with share/firmiana/include (FFI-inc) and
         `make --output=x` builds and links the shims
  norc, rc, san   the generated C and the shims compiled here with the flags of those modes, -Wall -Wextra -Werror on the shims"""
import atexit, json, os, shutil, tempfile, threading

RUNTIME = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "runtime")
_KITS, _LOCK = {}, threading.Lock()


def kit(elm):
    """`elm` copied to a scratch kit, bin/fmn and share/firmiana/include/fmn_ffi.h; one kit for a run"""
    with _LOCK:
        if elm not in _KITS:
            top = tempfile.mkdtemp(prefix="guide-kit-")
            atexit.register(shutil.rmtree, top, True)
            for d in ("bin", os.path.join("share", "firmiana", "include")):
                os.makedirs(os.path.join(top, d))
            shutil.copy2(elm, os.path.join(top, "bin", "fmn"))
            shutil.copy(os.path.join(RUNTIME, "fmn_ffi.h"), os.path.join(top, "share", "firmiana", "include"))
            _KITS[elm] = os.path.join(top, "bin", "fmn")
        return _KITS[elm]


def has_c(src):
    return os.path.exists(os.path.join(src, "cffi.json"))


def modes(src, modes):
    return ["exe"] + list(modes)


def build(src, elm, mode, work, elm_json, sh):
    """(ok, executable) or (False, compiler output); the same contract as run.build"""
    proj = os.path.join(work, "proj")
    shutil.rmtree(proj, ignore_errors=True)
    shutil.copytree(os.path.join(src, "c"), os.path.join(proj, "c"))
    os.makedirs(os.path.join(proj, "src"))
    shutil.copy(os.path.join(src, "Main.fmn"), os.path.join(proj, "src"))
    settings = json.load(open(os.path.join(src, "cffi.json")))
    json.dump(dict(elm_json, **settings), open(os.path.join(proj, "elm.json"), "w"))
    cffi = settings["firmiana"]["c-ffi"]
    target = os.path.join(src, "target")
    if os.path.exists(target) and open(target).read().strip() == "js":
        rc, so, se = sh([elm, "make", "src/Main.fmn", "--output=x.js"], proj)
        return rc == 0, so + se
    exe = os.path.join(work, "x")
    if mode == "exe":
        rc, so, se = sh([kit(elm), "make", "src/Main.fmn", "--output=" + exe], proj)
        return (True, exe) if rc == 0 else (False, so + se)
    out_c = os.path.join(work, "x.c")
    rc, so, se = sh([elm, "make", "src/Main.fmn", "--output=" + out_c, "--no-rc" if mode == "norc" else "--rc"], proj)
    if rc != 0: return False, so + se
    cc = os.environ.get("CC", "gcc")
    flags = ["-std=c99", "-O1", "-ffp-contract=off"]
    if mode in ("rc", "san"): flags.append("-DFMN_STATS")
    link = list(cffi.get("ldflags", []))
    if mode == "san":
        san = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g"]
        flags += san + ["-DFMN_NO_POOL"]
        link += san
    steps = [[cc] + flags + ["-w", "-c", out_c, "-o", out_c + ".o"]]
    objects = [out_c + ".o"]
    for i, s in enumerate(cffi["sources"]):
        o = os.path.join(work, "shim%d.o" % i)
        objects.append(o)
        # the shims as `make` compiles them (no -std), with warnings as errors
        steps.append([cc, "-O1", "-Wall", "-Wextra", "-Werror", "-I", RUNTIME] + (flags[3:]) + cffi.get("cflags", []) + ["-c", os.path.join(proj, s), "-o", o])
    steps.append([cc] + objects + link + ["-o", exe, "-lm"])
    for step in steps:
        rc, so, se = sh(step, work)
        if rc != 0: return False, "C COMPILER FAILED\n" + so + se
    return True, exe
