"""check.py -- FFI-CHECK: a C function whose signature is not the one of its `extern` is an error of `make`, for run.py.

One program with an extern of every kind and its shim (GOOD); each wrong case changes one C function (WRONG) and must stop with
C SIGNATURE MISMATCH, the line of the declaration in src/Main.fmn, the line of the function in c/shim.c, and the prototype.

  check-good    right shims build and run: two shims, _GNU_SOURCE at the top, relative includes, a macro of the function's name,
                a shim without fmn_ffi.h, strict "cflags", warnings kept, an extern that is not called, an extern in another module
  check-wrong   each entry of WRONG, with cc
  check-tcc     the good program and each entry of WRONG with tcc
  check-builds  one wrong and one right shim: --debug, run, --target=wasm, --target=win64, a native .gui
                (`fmn test`: firmiana-tests/test1/cffi.py)
  check-cxx     a C++ source, right and wrong
  check-broken  a shim that is not C: the report and the messages are those of the shim alone

A leg whose tools are missing says "(skipped: ...)", as in inc.py."""
import os, re, shutil, tempfile

import inc, mkhome

CASES = ["check-good", "check-wrong", "check-tcc", "check-builds", "check-cxx", "check-broken"]
TITLE = "C SIGNATURE MISMATCH"

EXTERNS = """extern "k_add" add : Int -> Int -> Int


extern "k_len" len : String -> Int


extern "k_name" name : Int -> String


extern "k_squares" squares : Int -> Vector Int


extern "k_sum" sum : Vector Int -> Int


extern "k_divmod" divMod : Int -> Int -> ( Int, Int )


extern "k_isqrt" isqrt : Int -> Maybe Int


extern task "k_load" load : String -> Task Int String


extern task "k_beep" beep : Task Never ()
"""

ASYNC = """

extern task async "k_later" later : Int -> Task String Int
"""

MAIN = """module Main exposing (main)

import Cli
import Console
import Io
import Task exposing (Task)


%s

main : Cli.Program
main =
    Cli.program Io.errorToString
        (Task.mapError never beep
            |> Task.andThen (\\_ -> load "x" |> Task.onError (\\code -> Task.succeed (String.fromInt code)))
            |> Task.andThen (\\text -> LATER |> Task.map (\\n -> text ++ String.fromInt n))
            |> Task.andThen (\\text -> Console.printLine (String.join " " (text :: pure)))
            |> Task.map (\\_ -> 0)
        )


pure : List String
pure =
    let
        ( q, r ) =
            divMod 17 5
    in
    [ String.fromInt (add 1 2)
    , String.fromInt (len "four")
    , name 7
    , String.fromInt (sum (squares 4))
    , String.fromInt q
    , String.fromInt r
    , Maybe.withDefault "none" (Maybe.map String.fromInt (isqrt 50))
    ]
"""

OUT = "loaded9 3 4 seven 14 3 2 7"

GOOD = """#include "fmn_ffi.h"

int64_t k_add(int64_t a, int64_t b) { return a + b; }

int64_t k_len(const char *p, size_t n) { (void)p; return (int64_t)n; }

fmn_str k_name(int64_t n) { return n == 7 ? fmn_ffi_string("seven", 5) : fmn_ffi_string("?", 1); }

fmn_ffi_vec k_squares(int64_t n) {
  int64_t *d, i;
  fmn_ffi_vec v = fmn_ffi_vector_alloc(FMN_EL_I64, (size_t)n, (void **)&d);
  for (i = 0; i < n; i++) d[i] = i * i;
  return v;
}

int64_t k_sum(const int64_t *d, size_t n) { int64_t s = 0; size_t i; for (i = 0; i < n; i++) s += d[i]; return s; }

void k_divmod(int64_t a, int64_t b, int64_t *q, int64_t *r) { *q = a / b; *r = a % b; }

int k_isqrt(int64_t n, int64_t *o) { int64_t r = 0; while ((r + 1) * (r + 1) <= n) r++; *o = r; return 0; }

int k_load(const char *p, size_t n, fmn_str *ok, int64_t *err) { (void)p; (void)n; (void)err; *ok = fmn_ffi_string("loaded", 6); return 0; }

int k_beep(void) { return 0; }
"""

GOOD_ASYNC = """
int k_later(int64_t n, int64_t *ok, fmn_str *err, fmn_ffi_pending pt) { (void)ok; (void)err; fmn_ffi_succeed_int(pt, n); return FMN_FFI_PENDING; }
"""

# id -> (the function, its text in GOOD, the wrong text, the prototype in the report)
WRONG = {
    "argument type": ("k_add", "int64_t k_add(int64_t a, int64_t b)", "int64_t k_add(double a, int64_t b)", "int64_t k_add(int64_t, int64_t)"),
    "result type": ("k_len", "int64_t k_len(", "double k_len(", "int64_t k_len(const char *, size_t)"),
    "narrower result": ("k_len", "int64_t k_len(", "int k_len(", "int64_t k_len(const char *, size_t)"),
    "too few arguments": ("k_len", "k_len(const char *p, size_t n) { (void)p; return (int64_t)n; }", "k_len(const char *p) { return *p; }", "int64_t k_len(const char *, size_t)"),
    "too many arguments": ("k_add", "int64_t b) { return a + b; }", "int64_t b, int64_t c) { return a + b + c; }", "int64_t k_add(int64_t, int64_t)"),
    "const of a String": ("k_len", "k_len(const char *p", "k_len(char *p", "int64_t k_len(const char *, size_t)"),
    "const of a Vector": ("k_sum", "k_sum(const int64_t *d", "k_sum(int64_t *d", "int64_t k_sum(const int64_t *, size_t)"),
    "element of a Vector": ("k_sum", "k_sum(const int64_t *d", "k_sum(const int32_t *d", "int64_t k_sum(const int64_t *, size_t)"),
    "char * for a String": ("k_name", "fmn_str k_name(int64_t n) { return n == 7 ? fmn_ffi_string(\"seven\", 5) : fmn_ffi_string(\"?\", 1); }",
                            "const char *k_name(int64_t n) { return n == 7 ? \"seven\" : \"?\"; }", "fmn_str k_name(int64_t)"),
    "a String for a Vector": ("k_squares", "fmn_ffi_vec k_squares(int64_t n) {", "fmn_str k_squares(int64_t n) { return fmn_ffi_string(\"\", (size_t)(n - n)); }\nfmn_ffi_vec other(int64_t n) {",
                              "fmn_ffi_vec k_squares(int64_t)"),
    "a tuple's out pointer": ("k_divmod", "int64_t *q, int64_t *r)", "int64_t *q, int32_t *r)", "void k_divmod(int64_t, int64_t, int64_t *, int64_t *)"),
    "a tuple returned": ("k_divmod", "void k_divmod(int64_t a, int64_t b, int64_t *q, int64_t *r) { *q = a / b; *r = a % b; }",
                         "struct two { int64_t q, r; } k_divmod(int64_t a, int64_t b) { struct two t; t.q = a / b; t.r = a % b; return t; }",
                         "void k_divmod(int64_t, int64_t, int64_t *, int64_t *)"),
    "Maybe without its out pointer": ("k_isqrt", "int k_isqrt(int64_t n, int64_t *o) { int64_t r = 0; while ((r + 1) * (r + 1) <= n) r++; *o = r; return 0; }",
                                      "int64_t k_isqrt(int64_t n) { return n; }", "int k_isqrt(int64_t, int64_t *)"),
    "a task's ok": ("k_load", "fmn_str *ok, int64_t *err) { (void)p; (void)n; (void)err; *ok = fmn_ffi_string(\"loaded\", 6); return 0; }",
                    "int64_t *ok, int64_t *err) { (void)p; (void)n; (void)err; *ok = 1; return 0; }", "int k_load(const char *, size_t, fmn_str *, int64_t *)"),
    "a task's err": ("k_load", "int64_t *err)", "int *err)", "int k_load(const char *, size_t, fmn_str *, int64_t *)"),
    "a task without arguments": ("k_beep", "k_beep(void) { return 0; }", "k_beep(int64_t *ok) { *ok = 0; return 0; }", "int k_beep(void)"),
    "async without the token": ("k_later", "fmn_str *err, fmn_ffi_pending pt) { (void)ok; (void)err; fmn_ffi_succeed_int(pt, n); return FMN_FFI_PENDING; }",
                                "fmn_str *err) { (void)err; *ok = n; return 0; }", "int k_later(int64_t, int64_t *, fmn_str *, fmn_ffi_pending)"),
}


def program(with_async=True, externs=None):
    text = MAIN % ((externs or EXTERNS) + (ASYNC if with_async else ""))
    return text.replace("LATER", "(later 9 |> Task.onError (\\_ -> Task.succeed 0))" if with_async else "Task.succeed 9")


def shim(with_async=True, wrong=None):
    text = GOOD + (GOOD_ASYNC if with_async else "")
    if wrong:
        _, old, new, _ = WRONG[wrong]
        assert text.count(old) == 1, wrong
        text = text.replace(old, new)
    return text


def line_of(text, what):
    return next(i for i, l in enumerate(text.split("\n"), 1) if what in l)


def refused(label, args, d, env, name, where="src/Main.fmn", c_line=True, out="app", said=()):
    """the command stops with the report: its title, both lines, the prototype of this function only, and no program"""
    fn, _, _, proto = WRONG[name]
    for f in (out, out + ".exe"):
        if os.path.exists(os.path.join(d, f)): os.remove(os.path.join(d, f))
    rc, so, se = inc.sh(args, d, env)
    text = re.sub(r"\x1b\[[0-9;]*m", "", so + se)
    source = open(os.path.join(d, where)).read()
    want = [TITLE, "%s:%d" % (where, line_of(source, '"%s"' % fn)), "    " + proto + "\n", "c/shim.c"] + list(said)
    if c_line: want.append("shim.c:%d" % line_of(open(os.path.join(d, "c", "shim.c")).read(), fn + "("))
    missing = [w for w in want if w not in text]
    others = [p for f, _, _, p in WRONG.values() if f != fn and "    " + p + "\n" in text]
    if rc == 0 or missing or others or os.path.exists(os.path.join(d, out)):
        return "%s: exit %s, missing %r, unwanted %r\n%s" % (label, rc, missing, others, text[-2500:])
    return label + " ok"


def make(exe, *args, out="app"):
    return [exe, "make", "src/Main.fmn", "--output=" + out] + list(args)


def edit(d, path, text):
    os.makedirs(os.path.dirname(os.path.join(d, path)), exist_ok=True)
    open(os.path.join(d, path), "w").write(text)


def built(label, exe, d, env, *args, expect=OUT):
    return inc.made(label, exe, list(args), d, env, "app", [os.path.join(d, "app")], expect)


def case_good(work, exe, env):
    res = []
    d = inc.project(work, "a project", main=program(), shim=shim())
    res.append(built("one shim", exe, d, env))
    c1 = inc.sh([exe, "make", "src/Main.fmn", "--output=x.c"], d, env)
    listed = os.path.exists(os.path.join(d, "x-ffi", "externs.h"))
    res.append("--output=x.c compiles no shim ok" if c1[0] == 0 and not listed else "x.c: exit %s, header %s" % (c1[0], listed))

    # two shims; the first needs _GNU_SOURCE before <string.h> and includes files beside it and in "include-dirs"; the second has a
    # macro of its function's name and no fmn_ffi.h, though the header has prototypes with fmn_str
    head, tail = shim().split("int64_t k_len(")
    first = ("#define _GNU_SOURCE\n#include <string.h>\n#include \"near.h\"\n#include \"sub/far.h\"\n#include \"dirs.h\"\n" + head
             + "static const char *use(const char *p) { return strchrnul(p, NEAR + FAR + DIRS); }\nint64_t k_len(" + tail)
    first = first.replace("{ (void)p; return (int64_t)n; }", "{ (void)use; (void)p; return (int64_t)n; }")
    first = first.replace("int64_t k_add(int64_t a, int64_t b) { return a + b; }\n", "")
    d = inc.project(work, "two shims", main=program(), shim=first,
                    cffi={"sources": ["c/shim.c", "c/more/shim.c"], "include-dirs": ["inc"],
                          "cflags": ["-Wall", "-Wextra", "-Wredundant-decls", "-Wstrict-prototypes", "-pedantic", "-std=c99", "-Werror"]})
    edit(d, "c/near.h", "#include \"sub/far.h\"\n#define NEAR 1\n")
    edit(d, "c/sub/far.h", "#ifndef FAR\n#include \"beside_far.h\"\n#endif\n")
    edit(d, "c/sub/beside_far.h", "#define FAR 1\n")
    edit(d, "inc/dirs.h", "#define DIRS 1\n")
    edit(d, "c/more/shim.c", "#include <stdint.h>\nint64_t k_add(int64_t a, int64_t b);\n#define k_add(a, b) (k_add)((b), (a))\n"
                             "int64_t (k_add)(int64_t a, int64_t b) { return a + b; }\n")
    res.append(built("two shims, includes, _GNU_SOURCE, macro, -Werror", exe, d, env))
    edit(d, "c/more/shim.c", "#include <stdint.h>\nint64_t k_add(int64_t a, int32_t b) { return a + b; }\n")
    rc, so, se = inc.sh(make(exe), d, env)
    res.append("the second shim is wrong ok" if rc != 0 and TITLE in so + se and "The C source c/more/shim.c" in so + se
               else "the second shim is wrong: exit %s\n%s" % (rc, (so + se)[-1500:]))

    # an extern that is not called is not checked; its shim has another signature
    d = inc.project(work, "not called", main=program() + "\n\nextern \"k_unused\" unused : Int -> Int\n", shim=shim() + "double k_unused(double x) { return x; }\n")
    res.append(built("an extern that is not called", exe, d, env))

    # the warnings of the shim are those of a compile without the check (clang: an unused static of the main file only)
    d = inc.project(work, "warnings", main=program(), shim="", cffi={"cflags": ["-Wall"]})
    with open(os.path.join(d, "c", "shim.c"), "wb") as f: f.write(shim().encode() + b"static int idle; /* caf\xe9 */\n")
    rc, so, se = inc.sh(make(exe), d, dict(env, LC_ALL="C.UTF-8"))
    res.append("warnings ok" if rc == 0 and "idle" in se and "shim.c:%d" % line_of(shim() + "static int idle", "static int idle") in se
               else "warnings: exit %s\n%s" % (rc, (so + se)[-1500:]))

    # the declarations in a module of a folder, make from another folder; then a wrong one there
    d = inc.project(work, "modules", main="", shim=shim())
    names = "add, beep, divMod, isqrt, later, len, load, name, squares, sum"
    edit(d, "src/Bind/Shapes.fmn", "module Bind.Shapes exposing (%s)\n\nimport Task exposing (Task)\n\n\n%s" % (names, EXTERNS + ASYNC))
    edit(d, "src/Main.fmn", program(externs="\n").replace(ASYNC, "").replace("import Cli\n", "import Bind.Shapes exposing (%s)\nimport Cli\n" % names))
    res.append(built("a module in a folder", exe, d, env))
    edit(d, "c/shim.c", shim(wrong="result type"))
    res.append(refused("a wrong one there", make(exe), d, env, "result type", where="src/Bind/Shapes.fmn"))
    rc, so, se = inc.sh([exe, "make", "Main.fmn", "--output=app"], os.path.join(d, "src"), env)
    res.append("from src/ ok" if rc != 0 and TITLE in so + se and "Shapes.fmn:%d" % line_of(open(os.path.join(d, "src/Bind/Shapes.fmn")).read(), '"k_len"') in so + se
               else "from src/: exit %s\n%s" % (rc, (so + se)[-1500:]))
    return res


def case_wrong(work, exe, env, *flags):
    tcc = "--cc=tcc" in flags
    d = inc.project(work, "a project", main=program(), shim=shim())
    res = [built("right", exe, d, env, *flags)]
    for name in WRONG:
        edit(d, "c/shim.c", shim(wrong=name))
        # tcc does not say where the function is
        res.append(refused(name, make(exe, *flags), d, env, name, c_line=not tcc))
    return res


def case_builds(work, exe, top, env, wasm):
    wrong = "const of a String"
    d = inc.project(work, "a project", main=program(), shim=shim())
    res = [built("debug", exe, d, env, "--debug"), inc.says("run", [exe, "run", "src/Main.fmn"], d, env, OUT)]
    edit(d, "c/shim.c", shim(wrong=wrong))
    res += [refused("debug, wrong", make(exe, "--debug"), d, env, wrong), refused("run, wrong", [exe, "run", "src/Main.fmn"], d, env, wrong)]

    if wasm:
        w = inc.project(work, "a wasm project", main=program(False), shim=shim(False))
        res.append(inc.made("wasm", exe, ["--target=wasm"], w, env, "app.wasm", [os.environ.get("WASMTIME", "wasmtime"), "run", "app.wasm"], OUT))
        edit(w, "c/shim.c", shim(False, wrong))
        res.append(refused("wasm, wrong", make(exe, "--target=wasm", out="app.wasm"), w, env, wrong, out="app.wasm"))
    else:
        res.append("wasm: (skipped: no wasi-sdk or wasmtime) ok")

    mingw = os.path.join(os.environ.get("FIRMIANA_MINGW") or os.path.join(os.path.dirname(inc.ROOT), "tools", "llvm-mingw-20261202"), "bin")
    cc = os.path.join(mingw, "x86_64-w64-mingw32-clang")
    if os.path.exists(cc):
        wenv = dict(env, FIRMIANA_CC=cc)
        res.append(refused("win64, wrong", make(exe, "--target=win64"), d, wenv, wrong))
        edit(d, "c/shim.c", shim())
        rc, so, se = inc.sh(make(exe, "--target=win64"), d, wenv)
        if rc != 0: res.append("win64: make failed\n" + (so + se)[-2000:])
        elif shutil.which("wine"):
            rc, so, se = inc.sh(["wine", os.path.join(d, "app.exe")], d, dict(os.environ, WINEDEBUG="-all"))
            res.append("win64 ok" if (rc, so.strip()) == (0, OUT) else "win64: wine exit %s, stdout %r\n%s" % (rc, so[-300:], se[-500:]))
        else: res.append("win64: (not run: no wine) ok")
    else:
        res.append("win64: (skipped: no llvm-mingw) ok")

    native = os.path.join(os.environ.get("GUI_HOST_DIR") or os.path.join(os.path.dirname(inc.ROOT), "gui-host"), "dist", "gui-native")
    if os.path.isfile(os.path.join(native, "libfmngui.a")):
        shutil.copytree(native, os.path.join(top, "share", "firmiana", "gui-native"))
        page = inc.PAGE.replace("which", "k_len").replace("k_len : Int", "len : String").replace("k_len 0", "len \"four\"")
        g = inc.project(work, "a page", main=page, shim=shim(False), deps=["elm/html@1.0.0"])
        res.append(inc.made("gui", exe, [], g, env, "app.gui"))
        edit(g, "c/shim.c", shim(False, wrong))
        res.append(refused("gui, wrong", make(exe, out="app.gui"), g, env, wrong, out="app.gui"))
    else:
        res.append("gui: (skipped: no gui-native of the GUI host) ok")
    return res


def case_cxx(work, exe, env):
    if not shutil.which("g++"): return ["C++: (skipped: no g++) ok"]
    text = "#include <string>\n" + shim().replace('#include "fmn_ffi.h"\n', 'extern "C" {\n#include "fmn_ffi.h"\n') + "}\n"
    d = inc.project(work, "a project", main=program(), shim="", cffi={"sources": ["c/shim.cpp"], "ldflags": ["-lstdc++"]})
    res = []
    for cc in ["gcc"] + (["clang"] if shutil.which("clang") else []):
        edit(d, "c/shim.cpp", text)
        res.append(built("C++ with " + cc, exe, d, env, "--cc=" + cc))
        for label, old, new in [("type", "k_add(int64_t a", "k_add(double a"), ("const", "k_len(const char *p", "k_len(char *p")]:
            edit(d, "c/shim.cpp", text.replace(old, new))
            rc, so, se = inc.sh(make(exe, "--cc=" + cc), d, env)
            said = so + se
            res.append("C++ with %s, wrong %s ok" % (cc, label) if rc != 0 and TITLE in said and "src/Main.fmn:" in said
                       else "C++ with %s, wrong %s: exit %s\n%s" % (cc, label, rc, said[-1500:]))
    return res


def case_broken(work, exe, env):
    """not C at all: the messages are those of the shim alone, without the unit and the header"""
    d = inc.project(work, "a project", main=program(), shim=shim() + "int broken(\n")
    rc, so, se = inc.sh(make(exe), d, env)
    text = so + se
    bad = [w for w in ("C SHIM FAILED", "shim.c:") if w not in text] + [w for w in (TITLE, "externs.h", "Main.fmn:", "In file included") if w in text]
    return ["a syntax error ok" if rc != 0 and not bad else "a syntax error: exit %s, %r\n%s" % (rc, bad, text[-1500:])]


def one(cid, elm, wasm):
    work = tempfile.mkdtemp(prefix="ffi-check-")
    home = os.path.join(work, "home"); mkhome.make(home)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    env.pop("C_INCLUDE_PATH", None); env.pop("CPATH", None)
    try:
        top, exe = inc.kit(work, elm)
        if cid == "check-good": return case_good(work, exe, env)
        if cid == "check-wrong": return case_wrong(work, exe, env)
        if cid == "check-tcc":
            return case_wrong(work, exe, env, "--cc=tcc") if shutil.which("tcc") else ["tcc: (skipped: no tcc) ok"]
        if cid == "check-builds": return case_builds(work, exe, top, env, wasm)
        if cid == "check-cxx": return case_cxx(work, exe, env)
        return case_broken(work, exe, env)
    except Exception as e:
        return ["EXCEPTION %r" % e]
    finally:
        if not os.environ.get("KEEP"): shutil.rmtree(work, ignore_errors=True)
        else: print("kept", work)
