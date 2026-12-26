"""inc.py -- FFI-inc: fmn_ffi.h is found in <bin>/../share/firmiana/include (terminal/src/FfiInclude.hs), for run.py.

The compiler is copied into a scratch kit, "a kit/bin/fmn" (the space is the point), and the header into its share folder with
a marker line; the shim returns which header it was compiled with: 1 beside the shim, 2 "include-dirs" or -I of "cflags",
3 the kit's.

  inc-kit     no copy of the header: make, run, --debug, --target=wasm (wasmtime), --target=win64 (Wine), a native .gui
  inc-beside  a copy beside the shim, in "include-dirs" or in a -I of "cflags" wins over the kit's
  inc-none    no header anywhere: the report says where fmn looked; no such note for another failure

A leg whose tools are missing says "(skipped: ...)": WASI_SDK_PATH and wasmtime; llvm-mingw ($FIRMIANA_MINGW, else
../tools/llvm-mingw-20261202) and Wine; gui-native of the GUI host ($GUI_HOST_DIR, else ../gui-host)."""
import json, os, shutil, subprocess, tempfile

import attach, mkhome

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
HEADER = os.path.join(ROOT, "runtime", "fmn_ffi.h")
CASES = ["inc-kit", "inc-beside", "inc-none"]

SHIM = """#include "fmn_ffi.h"

int64_t which(int64_t x) {
#if defined(FROM_BESIDE)
  return x + 1;
#elif defined(FROM_DIRS)
  return x + 2;
#elif defined(FROM_KIT)
  return x + 3;
#else
  return x;
#endif
}
"""

CLI = """module Main exposing (main)

import Cli
import Console
import Io
import Task


extern "which" which : Int -> Int


main : Cli.Program
main =
    Cli.program Io.errorToString (Console.printLine (String.fromInt (which 0)) |> Task.map (\\_ -> 0))
"""

PAGE = """module Main exposing (main)

import Html exposing (Html)


extern "which" which : Int -> Int


main : Html msg
main =
    Html.text (String.fromInt (which 0))
"""


def header(path, mark):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    shutil.copy(HEADER, path)
    with open(path, "a") as f: f.write("#define %s 1\n" % mark)


def kit(work, elm, name="a kit", share="include"):
    """a kit layout; share: "include" (with the header), "share" (share/firmiana without include) or None"""
    top = os.path.join(work, name)
    os.makedirs(os.path.join(top, "bin"))
    exe = os.path.join(top, "bin", "fmn")
    shutil.copy2(elm, exe)
    if share: os.makedirs(os.path.join(top, "share", "firmiana"))
    if share == "include": header(os.path.join(top, "share", "firmiana", "include", "fmn_ffi.h"), "FROM_KIT")
    return top, exe


def project(work, name, main=CLI, shim=SHIM, cffi=None, deps=()):
    d = os.path.join(work, name)
    os.makedirs(os.path.join(d, "src")); os.makedirs(os.path.join(d, "c"))
    open(os.path.join(d, "src", "Main.fmn"), "w").write(main)
    open(os.path.join(d, "c", "shim.c"), "w").write(shim)
    ej = attach.elm_json(list(deps))
    for n in ej["dependencies"]["direct"]: ej["dependencies"]["indirect"].pop(n, None)
    if deps: ej["dependencies"]["indirect"]["elm/virtual-dom"] = "1.0.3"     # elm/html needs it
    ej["firmiana"] = {"c-ffi": dict({"sources": ["c/shim.c"]}, **(cffi or {}))}
    json.dump(ej, open(os.path.join(d, "elm.json"), "w"))
    return d


def sh(args, cwd, env, limit=600):
    p = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True, errors="replace", timeout=limit)
    return p.returncode, p.stdout, p.stderr


def says(label, args, cwd, env, expect):
    rc, out, err = sh(args, cwd, env)
    if rc != 0 or out.strip() != expect:
        return "%s: exit %s, stdout %r, expected %r\n%s" % (label, rc, out.strip()[-300:], expect, err[-1500:])
    return label + " ok"


def made(label, exe, args, d, env, out, run=None, expect=None):
    """`fmn make` to `out` (args: extra flags), then the command `run` of the result, when given"""
    rc, so, se = sh([exe, "make", "src/Main.fmn", "--output=" + out] + args, d, env)
    if rc != 0: return "%s: make failed\n%s" % (label, (so + se)[-2000:])
    if run is None:
        return label + " ok" if os.path.isfile(os.path.join(d, out)) else "%s: no file %s" % (label, out)
    return says(label, run, d, env, expect)


def case_kit(work, elm, env, wasm):
    top, exe = kit(work, elm)
    d = project(work, "a project")
    res = [made("make", exe, [], d, env, "app", [os.path.join(d, "app")], "3"),
           says("run", [exe, "run", "src/Main.fmn"], d, env, "3"),
           made("debug", exe, ["--debug"], d, env, "appd", [os.path.join(d, "appd")], "3")]
    if wasm:
        res.append(made("wasm", exe, ["--target=wasm"], d, env, "app.wasm", [os.environ.get("WASMTIME", "wasmtime"), "run", "app.wasm"], "3"))
    else:
        res.append("wasm: (skipped: no wasi-sdk or wasmtime) ok")
    mingw = os.path.join(os.environ.get("FIRMIANA_MINGW") or os.path.join(os.path.dirname(ROOT), "tools", "llvm-mingw-20261202"), "bin")
    cc = os.path.join(mingw, "x86_64-w64-mingw32-clang")
    if os.path.exists(cc) and shutil.which("wine"):
        # Wine runs with the real HOME, so that it keeps its prefix
        rc, so, se = sh([exe, "make", "src/Main.fmn", "--output=appw", "--target=win64"], d, dict(env, FIRMIANA_CC=cc))
        if rc != 0: res.append("win64: make failed\n" + (so + se)[-2000:])
        else:
            rc, so, se = sh(["wine", os.path.join(d, "appw.exe")], d, dict(os.environ, WINEDEBUG="-all"))
            res.append("win64 ok" if (rc, so.strip()) == (0, "3") else "win64: wine exit %s, stdout %r\n%s" % (rc, so[-300:], se[-500:]))
    else:
        res.append("win64: (skipped: no llvm-mingw or wine) ok")
    native = os.path.join(os.environ.get("GUI_HOST_DIR") or os.path.join(os.path.dirname(ROOT), "gui-host"), "dist", "gui-native")
    if os.path.isfile(os.path.join(native, "libfmngui.a")):
        shutil.copytree(native, os.path.join(top, "share", "firmiana", "gui-native"))
        g = project(work, "a page", main=PAGE, deps=["elm/html@1.0.0"])
        res.append(made("gui", exe, [], g, env, "app.gui"))
    else:
        res.append("gui: (skipped: no gui-native of the GUI host) ok")
    return res


def case_beside(work, elm, env):
    _, exe = kit(work, elm)
    res = []
    for label, cffi, where, mark, expect in [
            ("beside", None, "c", "FROM_BESIDE", "1"),
            ("include-dirs", {"include-dirs": ["inc"]}, "inc", "FROM_DIRS", "2"),
            ("cflags", {"cflags": ["-Iinc"]}, "inc", "FROM_DIRS", "2")]:
        d = project(work, label, cffi=cffi)
        header(os.path.join(d, where, "fmn_ffi.h"), mark)
        res.append(made(label, exe, [], d, env, "app", [os.path.join(d, "app")], expect))
    return res


NOTE = "is in none of the folders where I"


def fails(label, exe, d, env, has, lacks=()):
    rc, so, se = sh([exe, "make", "src/Main.fmn", "--output=app"], d, env)
    out = so + se
    missing = [t for t in ["C SHIM FAILED"] + list(has) if t not in out]
    extra = [t for t in lacks if t in out]
    if rc == 0 or missing or extra:
        return "%s: exit %s, missing %r, unwanted %r\n%s" % (label, rc, missing, extra, out[-2000:])
    return label + " ok"


def case_none(work, elm, env):
    res = []
    for label, share in [("no include folder", "share"), ("no share folder", None)]:
        top, exe = kit(work, elm, "kit " + label, share)
        d = project(work, "proj " + label)
        res.append(fails(label, exe, d, env, [NOTE, os.path.join(d, "c") + "   (", "there is no such folder",
                                             os.path.join(top, "share", "firmiana", "include")]))
    _, exe = kit(work, elm)
    d = project(work, "syntax", shim=SHIM + "int broken(\n")
    res.append(fails("another error, header found", exe, d, env, [], [NOTE]))
    _, bare = kit(work, elm, "kit bare", None)
    d = project(work, "other", shim='#include "no_such_header.h"\n')
    res.append(fails("another error, header not named", bare, d, env, [], [NOTE]))
    return res


def one(cid, elm, wasm):
    work = tempfile.mkdtemp(prefix="ffi-inc-")
    home = os.path.join(work, "home"); mkhome.make(home)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    env.pop("C_INCLUDE_PATH", None); env.pop("CPATH", None)     # they would be another place for the header
    try:
        if cid == "inc-kit": return case_kit(work, elm, env, wasm)
        if cid == "inc-beside": return case_beside(work, elm, env)
        return case_none(work, elm, env)
    except Exception as e:
        return ["EXCEPTION %r" % e]
    finally:
        if not os.environ.get("KEEP"): shutil.rmtree(work, ignore_errors=True)
        else: print("kept", work)
