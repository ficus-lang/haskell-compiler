"""FFI-test: `fmn test` in a project with "c-ffi" (terminal/src/FfiProject.hs), for run.py.

The compiler is copied into a kit, bin/fmn with share/firmiana/include/fmn_ffi.h, so no project has a copy of the header. The
project folder has a space. It uses "include-dirs", a relative -I in "cflags", and (native only) a static library built here,
named by "libraries" and a relative -L in "ldflags". Then: passing tests (also run from tests/), a failing test, a shim that
does not compile or has another signature, --target=wasm, and `extern task async` in a WASM test."""
import json, os, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
HEADER = os.path.join(HERE, "..", "..", "runtime", "fmn_ffi.h")

SHIM_FMN = """module Shim exposing (offset, twice)


extern "shim_twice" twice : Int -> Int


extern "shim_offset" offset : Int -> Int
"""

SHIM_C = """#include "fmn_ffi.h"
#include "offset.h"     /* "include-dirs" */
#include "factor.h"     /* -I of "cflags" */

int64_t shim_twice(int64_t x) { return FACTOR * x; }
int64_t shim_offset(int64_t x) { return x + OFFSET(); }
"""

ASYNC_C = """#include "fmn_ffi.h"

int shim_slow(int64_t x, int64_t *ok, fmn_str *err, fmn_ffi_pending pt) {
  (void)ok; (void)err;
  fmn_ffi_succeed_int(pt, x);
  return FMN_FFI_PENDING;
}
"""


def test_module(name, label, call, expect):
    return ("module %s exposing (suite)\n\nimport Expect\nimport Shim\nimport Test\n\n\nsuite =\n"
            "    Test.test \"%s\" <| \\_ -> Expect.equal %s (%s)\n" % (name, label, expect, call))


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write(text)


def project(top, name, library, cc=("cc",), ar="ar"):     # cc, ar: the tools of the library (winnative.py: those of llvm-mingw)
    d = os.path.join(top, name)
    cffi = {"sources": ["c/shim.c"], "include-dirs": ["inc"], "cflags": ["-Iextra"]}
    if library:
        cffi.update({"libraries": ["mine"], "ldflags": ["-Llib"]})
        write(os.path.join(d, "lib", "mine.c"), "long mine_offset(void) { return 100; }\n")
        for cmd in ([*cc, "-c", "mine.c", "-o", "mine.o"], [ar, "rcs", "libmine.a", "mine.o"]):
            subprocess.run(cmd, cwd=os.path.join(d, "lib"), check=True)
    elm = json.load(open(os.path.join(HERE, "project", "elm.json")))
    elm["firmiana"] = {"c-ffi": cffi}
    write(os.path.join(d, "elm.json"), json.dumps(elm))
    write(os.path.join(d, "src", "Shim.fmn"), SHIM_FMN)
    write(os.path.join(d, "c", "shim.c"), SHIM_C)
    write(os.path.join(d, "inc", "offset.h"),
          "long mine_offset(void);\n#define OFFSET() mine_offset()\n" if library else "#define OFFSET() 100\n")
    write(os.path.join(d, "extra", "factor.h"), "#define FACTOR 2\n")
    write(os.path.join(d, "tests", "PassTests.elm"), test_module("PassTests", "twice", "Shim.twice 21", "42"))
    write(os.path.join(d, "tests", "OffsetTests.elm"), test_module("OffsetTests", "offset", "Shim.offset 5", "105"))
    return d


def fail_module(d):
    write(os.path.join(d, "tests", "FailTests.elm"), test_module("FailTests", "wrong on purpose", "Shim.twice 1", "3"))


def run(check, elm, safe, cap, tmp, env, wasm):
    kit = os.path.join(tmp, "a kit")
    os.makedirs(os.path.join(kit, "bin")); os.makedirs(os.path.join(kit, "share", "firmiana", "include"))
    exe = shutil.copy2(elm, os.path.join(kit, "bin", "fmn"))
    shutil.copy(HEADER, os.path.join(kit, "share", "firmiana", "include"))

    def firmiana(cwd, *args):
        r = subprocess.run(cap + [safe, exe, "test", *args], cwd=cwd, env=env, capture_output=True, text=True, errors="replace")
        return r.returncode, r.stdout, r.stderr

    def passes(tag, cwd, *args):
        rc, out, err = firmiana(cwd, *args)
        check(tag, rc == 0 and "TEST RUN PASSED" in out, "%d %s %s" % (rc, out[-300:], err))

    def fails(tag, cwd, *args):
        rc, out, err = firmiana(cwd, *args)
        check(tag, rc == 2 and "wrong on purpose" in out and "TEST RUN FAILED" in out, "%d %s %s" % (rc, out[-300:], err))

    for target, name, library in [([], "native", True)] + ([(["--target=wasm"], "wasm", False)] if wasm else []):
        d = project(tmp, "a %s project" % name, library)
        passes("c-ffi %s: passing tests" % name, d, *target)
        if not target:
            passes("c-ffi native: run from tests/", os.path.join(d, "tests"), *target)
        fail_module(d)
        fails("c-ffi %s: failing test" % name, d, *target)

    d = project(tmp, "a broken project", False)
    write(os.path.join(d, "c", "shim.c"), SHIM_C + "int broken(\n")
    rc, out, err = firmiana(d)
    check("c-ffi: a shim that does not compile", rc == 1 and "C SHIM FAILED" in err and "Running" not in out, "%d %s" % (rc, err))

    # FFI-CHECK: the declaration's path is that of the tested project, not of the generated one
    d = project(tmp, "a project with another signature", False)
    write(os.path.join(d, "c", "shim.c"), SHIM_C.replace("shim_twice(int64_t x)", "shim_twice(double x)"))
    rc, out, err = firmiana(d)
    check("c-ffi: a C function of another signature", rc == 1 and "C SIGNATURE MISMATCH" in err and "src/Shim.fmn:4:" in err
          and "for src/Shim.fmn, line 4" in err and "Running" not in out, "%d %s" % (rc, err))

    if wasm:
        d = project(tmp, "an async project", False)
        write(os.path.join(d, "src", "Shim.fmn"),
              "module Shim exposing (offset, slow, twice)\n\nimport Task exposing (Task)\n\n\nextern \"shim_twice\" twice : Int -> Int\n\n\n"
              "extern \"shim_offset\" offset : Int -> Int\n\n\nextern task async \"shim_slow\" slow : Int -> Task String Int\n")
        write(os.path.join(d, "c", "async.c"), ASYNC_C)
        elm = json.load(open(os.path.join(d, "elm.json")))
        elm["firmiana"]["c-ffi"]["sources"].append("c/async.c")
        write(os.path.join(d, "elm.json"), json.dumps(elm))
        write(os.path.join(d, "tests", "PassTests.elm"),
              test_module("PassTests", "slow", "always (Shim.twice 21) (Shim.slow 1)", "42"))
        rc, out, err = firmiana(d, "--target=wasm")
        check("c-ffi wasm: extern task async refused as make does",
              rc == 1 and "EXTERN TASK ASYNC ON WASM" in err and "shim_slow" in err, "%d %s %s" % (rc, out[-300:], err))
