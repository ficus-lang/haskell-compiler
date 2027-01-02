#!/usr/bin/env python3
"""fmnpkgcmds.py --compiler FIRMIANA [--new EXE] [--elm-ref EXE] [--work DIR] [--only app,lock,mixed,errors,folder,site,elm,lsp] [-j 2]
PKG-FMN (docs/notes/PKG-FMN.md): packages with .fmn modules, as dependencies from git and as the project itself.

Every part runs with FIRMIANA (the Haskell compiler) and, with --new, with the self-hosted one; the two must give the same exit code and text.
Nothing leaves this computer: git's github.com is a local remote (gitpkgcmds.py), the package site of part site is winnet.Site.

app     an application with fmnpkg/lazy-list (firmiana-lang/lazy-list 1.0.0) from a git tag: the lock, C, WebAssembly, JavaScript, the second build,
        docs.json; LList and Lazy in the package and in the application; a .elm module may import the package and not the overlay
lock    an application with an empty "firmiana" object: `install` writes firmiana.lock
mixed   a package that uses much of what only Firmiana has, beside a .elm module, in an application with other packages than its own
errors  what is wrong inside a dependency is reported with its module and line, or refused
folder  make, --docs, publish and test in the package's own folder, and errors there
site    diff and bump against a published version
elm     an Elm package is as it was: the text and the files equal to those of --elm-ref
lsp     fmn lsp on the package (the Haskell compiler only: the self-hosted one has no lsp)"""
import argparse, hashlib, json, os, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE); sys.path.insert(0, os.path.join(os.path.dirname(HERE), "lsp")); sys.path.append(os.path.dirname(HERE))
import e1smoke
import gitpkgcmds as g
import pkgcmds
import runtime_cut                                      # firmiana-tests/
from crashes import crashed                             # INTEG-40B: two equal crashes are not "the same"
import winnet

CORE = {"elm/core": "1.0.0 <= v < 2.0.0"}
LAZY = "firmiana-lang/lazy-list"


def lazy_files():
    d = os.path.join(HERE, "fmnpkg", "lazy-list")
    return {os.path.relpath(os.path.join(r, f), d): open(os.path.join(r, f), "rb").read() for r, _, fs in os.walk(d) if "elm-stuff" not in r for f in fs}


def package(name, modules, deps=None, exposed=None, version="1.0.0", test=None):
    """modules: path below src -> text"""
    names = sorted(p.rsplit(".", 1)[0].replace("/", ".") for p in modules)
    j = {"type": "package", "name": name, "summary": "a test package", "license": "BSD-3-Clause", "version": version, "exposed-modules": exposed or names,
         "elm-version": "0.19.0 <= v < 0.20.0", "dependencies": dict(CORE, **(deps or {})), "test-dependencies": test or {}}
    return dict({"elm.json": json.dumps(j, indent=4).encode(), "LICENSE": b"BSD\n", "README.md": b"# test\n"}, **{"src/" + p: t.encode() for p, t in modules.items()})


def program(imports, lines):
    """a Cli.program that prints the lines (expressions of type String)"""
    return ("module Main exposing (main)\n\nimport Cli\nimport Console\n" + "".join("import %s\n" % i for i in imports) + "import Task\n\n\nmain : Cli.Program\nmain =\n    Cli.program identity\n        (Task.map (\\_ -> 0)\n            (Console.print\n"
            + "                (String.join \"\\n\"\n                    [ " + "\n                    , ".join(lines) + "\n                    ]\n                    ++ \"\\n\"\n                )\n            )\n        )\n")


LAZY_MAIN = program(["LList exposing (LList(..))", "LList.Extra as Extra", "Lazy", "Old"],
                    ["Debug.toString (Extra.toList (Extra.take 5 (Extra.map (\\n -> n * n) (Extra.iterate (\\n -> n + 1) 0))))",
                     "Debug.toString (Extra.toList (Extra.append own (Extra.fromList [ 7, 8 ])))", "Debug.toString Old.firsts"]) + """

own : LList Int
own =
    Cons 1 (Lazy.makeLazy (\\_ -> Cons 2 (Lazy.makeLazy (\\_ -> Nil))))
"""
OLD = """module Old exposing (firsts)

import LList.Extra


firsts : List Int
firsts =
    LList.Extra.toList (LList.Extra.take 3 (LList.Extra.repeat 4))
"""
LAZY_OUT = "[0,1,4,9,16]\n[1,2,7,8]\n[4,4,4]\n"

KIT = {"Kit.fmn": """module Kit exposing (bits, bytes, doubled, firstWord, later, save, sum, views)

{-| A kit.

@docs bits, bytes, doubled, firstWord, later, save, sum, views

-}

import Bytes
import Bytes.Encode
import Concurrent
import FileSystem
import Io
import Iter
import Kit.Old
import Task exposing (Task)
import Utf8
import Vector
import Word64
import Word8 exposing (Word8)


{-| Operators. -}
bits : Int -> Int
bits n =
    (n &&& 12) ||| (1 <<< 4)


{-| `Vector` without an import of its type. -}
bytes : String -> Vector Word8
bytes text =
    Utf8.encode text


{-| From the Elm module. -}
doubled : Int -> Int
doubled =
    Kit.Old.double


{-| A Word64. -}
firstWord : String
firstWord =
    Word64.toString (Word64.fromInt 7)


{-| A process. -}
later : Int -> Task Never String
later n =
    Concurrent.spawn (Task.succeed (n + 1))
        |> Task.andThen Concurrent.await
        |> Task.map
            (\\exit ->
                case exit of
                    Concurrent.Done m ->
                        "done " ++ String.fromInt m

                    _ ->
                        "failed"
            )


{-| A file, with Bytes. -}
save : String -> Task Io.Error Int
save path =
    FileSystem.writeBytes path (Bytes.Encode.encode (Bytes.Encode.string "abc"))
        |> Task.andThen (\\_ -> FileSystem.readBytes path)
        |> Task.map Bytes.width


{-| A range. -}
sum : Int -> Int
sum n =
    Iter.foldl (+) 0 (1 .. n)


{-| Vectors. -}
views : Int -> List Int
views n =
    Vector.toList (Vector.map (\\x -> x * x) (Vector.fromList [ n, n + 1 ]))
""", "Kit/Old.elm": """module Kit.Old exposing (double)


double : Int -> Int
double n =
    2 * n
"""}
KIT_MAIN = """module Main exposing (main)

import Cli
import Console
import FileSystem
import Io
import Kit
import Task exposing (Task)
import Vector
import Word8


main : Cli.Program
main =
    Cli.program identity
        (Task.map2 (\\a b -> String.join "\\n" (a :: String.fromInt b :: pure) ++ "\\n") (Task.mapError never (Kit.later 1)) saved
            |> Task.andThen Console.print
            |> Task.map (\\_ -> 0)
        )


saved : Task x Int
saved =
    Kit.save "kit.tmp"
        |> Task.andThen (\\n -> FileSystem.readText "kit.tmp" |> Task.map (\\t -> n + String.length t))
        |> Task.onError (\\_ -> Task.succeed -1)


pure : List String
pure =
    [ String.fromInt (Kit.bits 31)
    , Debug.toString (List.map Word8.toInt (Vector.toList (Kit.bytes "é")))
    , String.fromInt (Kit.doubled 21)
    , Kit.firstWord
    , String.fromInt (Kit.sum 10)
    , Debug.toString (Kit.views 3)
    , String.fromInt (5 ||| 2)
    ]
"""
# `derive` is not for JavaScript yet, in an application either
LEVEL = {"Level.fmn": """module Level exposing (Level(..), choose, names)


type Level
    = Low
    | High
    where derive compare, toString


choose : Level -> Level -> Level
choose a b =
    if a < b then b else a


names : List String
names =
    List.map Level.toString [ Low, High ]
"""}
KIT_OUT = "done 2\n6\n28\n[195,169]\n42\n7\n55\n[9,16]\n7\n"

LIB = "module Lib exposing (x)\n\n%s\n\nx : Int\nx =\n    %s\n"
# name: (files below src, exposed modules, what the report says)
ERRORS = {
    "a wrong import": ({"Lib.fmn": LIB % ("import LLst\n", "1")}, None, ["ERROR IN A DEPENDENCY", "alice/lib 1.0.0", "MODULE NOT FOUND", "src/Lib.fmn", "3| import LLst"]),
    "a type error": ({"Lib.fmn": LIB % ("", "\"no\"")}, None, ["ERROR IN A DEPENDENCY", "alice/lib 1.0.0", "TYPE MISMATCH", "src/Lib.fmn", "7| \"no\""]),
    "a syntax error": ({"Lib.fmn": LIB % ("", "(1")}, None, ["ERROR IN A DEPENDENCY", "UNFINISHED PARENTHESES", "src/Lib.fmn"]),
    "errors in two modules": ({"Lib.fmn": LIB % ("import Two\n", "Two.y + \"\""), "Two.fmn": "module Two exposing (y)\n\n\ny : Int\ny =\n    nothing\n\n", "Three.fmn": "module Three exposing (z)\n\n\nz : Int\nz =\n    'a'\n"},
                              None, ["src/Two.fmn", "nothing", "src/Three.fmn"]),
    "a .elm module that imports the overlay": ({"Lib.fmn": LIB % ("import Old\nimport LList\n", "Old.y"), "Old.elm": "module Old exposing (y)\n\nimport LList\n\n\ny : Int\ny =\n    1\n"}, None, ["MODULE NOT FOUND", "src/Old.elm", "import LList"]),
    "a .elm module with Firmiana syntax": ({"Lib.fmn": LIB % ("import Old\n", "Old.y"), "Old.elm": "module Old exposing (y)\n\n\ny : Int\ny =\n    1 ||| 2\n"}, None, ["ERROR IN A DEPENDENCY", "src/Old.elm"]),
    "a module as .elm and as .fmn": ({"Lib.fmn": LIB % ("import Two\n", "1"), "Two.fmn": "module Two exposing (y)\n\n\ny = 1\n", "Two.elm": "module Two exposing (y)\n\n\ny = 1\n"}, ["Lib"], ["AMBIGUOUS IMPORT", "src/Two.elm", "src/Two.fmn"]),
    "an extern": ({"Lib.fmn": "module Lib exposing (x)\n\n\nx : Float\nx =\n    root 2\n\n\nextern \"cbrt\" root : Float -> Float\n"}, None, ["PACKAGE WITH EXTERNS", "alice/lib 1.0.0", "Lib.root"]),
    "an import cycle": ({"Lib.fmn": LIB % ("import Two\n", "Two.y"), "Two.fmn": "module Two exposing (y)\n\nimport Lib\n\n\ny : Int\ny =\n    Lib.x\n"}, None, ["IMPORT CYCLE IN A DEPENDENCY", "Lib", "Two"]),
    "an exposed module that is missing": ({"Lib.fmn": LIB % ("", "1")}, ["Gone", "Lib"], ["MISSING MODULE IN A DEPENDENCY", "Gone"]),
    "a wrapper of the host without elm/json": ({"Lib.fmn": LIB % ("import Firmiana.Host.Dialog\n", "1")}, None, ["MODULE NOT FOUND", "Firmiana.Host.Dialog", "elm/json"]),
    "two modules that only Firmiana has, not in an Elm package": ({"Lib.elm": LIB % ("import LList\n", "1")}, None, ["PROBLEM BUILDING DEPENDENCIES", "alice/lib 1.0.0"]),
}


class Part:
    """one part with one compiler: its own home, remote and folders"""
    def __init__(self, name, k, exe, top):
        self.k, self.exe, self.name, self.lines, self.results = k, exe, name, [], []
        self.d = os.path.join(top, name, k); shutil.rmtree(self.d, ignore_errors=True); os.makedirs(self.d)
        self.home = e1smoke.fresh_home(os.path.join(self.d, "home"))
        self.remote = g.Remote(os.path.join(self.d, "remote"))
        self.env = dict(e1smoke.env_for(self.home), https_proxy="http://127.0.0.1:9", http_proxy="http://127.0.0.1:9", GIT_CONFIG_NOSYSTEM="1",
                        GIT_CONFIG_GLOBAL=g.git_config(self.d, self.remote.root))
        self.bad = 0; self.lacks = set()     # cases this compiler cannot run: not compared with the other one

    def say(self, ok, text, detail=""):
        self.bad += not ok
        self.lines.append(("ok   " if ok else "FAIL ") + "%s %s: %s" % (self.k, self.name, text) + ("" if ok or not detail else "\n" + str(detail)[-3000:]))

    def run(self, args, cwd, stdin=b"y\n", env=None):
        p = subprocess.run(g.CAP + args, cwd=cwd, env=env or self.env, input=stdin, capture_output=True)
        text = g.normal((p.stdout + p.stderr).decode(errors="replace"), self.d)
        return p.returncode, re.sub(r"(Verifying dependencies \(\d+/\d+\)|Compiling \(\d+\)|Compiling \.\.\.)\s*", "", text)

    def case(self, name, args, cwd, code, has=(), hasnt=(), env=None):
        rc, text = self.run([self.exe] + args, cwd, env=env)
        words = " ".join(text.split())
        missing = [h for h in has if " ".join(h.split()) not in words] + ["not: " + h for h in hasnt if h in words]
        self.say(rc == code and not missing, name, "exit %d, want %d; missing %r\n%s" % (rc, code, missing, text))
        self.results.append((name, rc, text))
        return rc == code

    def answer(self, args, cwd, before):
        """run ARGS; while it asks [Y/n] do BEFORE, then say yes"""
        p = subprocess.Popen(g.CAP + args, cwd=cwd, env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        seen = b""
        while b"[Y/n]: " not in seen:
            more = os.read(p.stdout.fileno(), 4096)
            if not more: break
            seen += more
        before()
        rest = p.communicate(b"y\n", timeout=600)[0]
        return p.returncode, g.normal((seen + rest).decode(errors="replace"), self.d)

    def write(self, name, files):
        d = os.path.join(self.d, name); shutil.rmtree(d, ignore_errors=True)
        for p, b in files.items():
            os.makedirs(os.path.dirname(os.path.join(d, p)), exist_ok=True); open(os.path.join(d, p), "wb").write(b if isinstance(b, bytes) else b.encode())
        return d

    def app(self, name, modules, direct=None, indirect=None):
        j = json.loads(json.dumps(g.APP)); j["firmiana"] = {}
        j["dependencies"]["direct"].update(direct or {}); j["dependencies"]["indirect"].update(indirect or {})
        return self.write(name, dict({"elm.json": json.dumps(j, indent=4)}, **{"src/" + p: t for p, t in modules.items()}))

    def targets(self, app, want, js=True):
        """the program as C, WebAssembly and JavaScript (also with --optimize when no Debug is in it): each prints WANT"""
        main = open(os.path.join(app, "src", "Main.fmn")).read()
        builds = [("C", ["--output=main"], ["./main"]), ("WebAssembly", ["--output=main.wasm", "--target=wasm"], ["wasmtime", "run", "--dir=.", "main.wasm"]), ("JavaScript", ["--output=main.js"], ["node", "main.js"])]
        if "Debug." not in main: builds.append(("JavaScript --optimize", ["--output=opt.js", "--optimize"], ["node", "opt.js"]))
        for what, args, cmd in builds if js else builds[:2]:
            if what == "WebAssembly" and not os.environ.get("WASI_SDK_PATH"): self.lines.append("     WebAssembly: SKIP (WASI_SDK_PATH is not set)"); continue
            env = dict(self.env, PATH=os.environ["PATH"])
            if self.case("make to " + what, ["make", "src/Main.fmn"] + args, app, 0, env=env):
                p = subprocess.run(g.CAP + cmd, cwd=app, env=env, stdin=subprocess.DEVNULL, capture_output=True)
                out = p.stdout.decode(errors="replace").replace("Compiled in DEV mode. Follow the advice at https://elm-lang.org/0.19.3/optimize for better performance and smaller assets.\n", "")
                self.say(p.returncode == 0 and out == want, "the program as " + what, "exit %d\n%s\n%s" % (p.returncode, out, p.stderr.decode(errors="replace")))

    def cached(self, pkg, *path): return os.path.join(self.home, "0.19.3", "packages", pkg, "1.0.0", *path)


def app(t):
    files = lazy_files(); commit = t.remote.publish(LAZY, files, "1.0.0")
    d = t.app("app", {"Main.fmn": LAZY_MAIN, "Old.elm": OLD})
    t.case("install from a tag", ["install", LAZY, "1.0.0"], d, 0, ["Success!"])
    lock = os.path.join(d, "firmiana.lock")
    entry = json.load(open(lock))["packages"].get(LAZY) if os.path.exists(lock) else None
    t.say(entry == {"version": "1.0.0", "source": "git+https://github.com/" + LAZY, "commit": commit, "tree": g.tree_hash(files)}, "firmiana.lock has the commit and the tree hash", entry)
    docs = t.cached(LAZY, "docs.json")
    names = [m["name"] for m in json.load(open(docs))] if os.path.exists(docs) else None
    t.say(names == ["LList.Extra"], "docs.json in the cache: LList.Extra alone", names)
    t.targets(d, LAZY_OUT)
    # the second build: neither the package nor the application is compiled again
    store = t.cached(LAZY, "artifacts-firmiana.dat")
    before, js = os.stat(store).st_mtime_ns if os.path.exists(store) else None, open(os.path.join(d, "main.js"), "rb").read()
    t.case("the second build", ["make", "src/Main.fmn", "--output=main.js"], d, 0)
    shutil.rmtree(os.path.join(d, "elm-stuff"))
    t.case("a build without elm-stuff, --offline", ["make", "src/Main.fmn", "--output=main.js", "--offline"], d, 0)
    t.say(before is not None and os.stat(store).st_mtime_ns == before, "the compiled package is taken from the cache")
    t.say(open(os.path.join(d, "main.js"), "rb").read() == js, "the same JavaScript from the cache")
    open(os.path.join(d, "src", "Old.elm"), "w").write(OLD.replace("import LList.Extra\n", "import LList.Extra\nimport LList\n"))
    t.case("a .elm module of the application gets no LList", ["make", "src/Main.fmn", "--output=main.js"], d, 1, ["MODULE NOT FOUND", "src/Old.elm", "import LList"])

BYTES_MAIN = g.MAIN.replace("Matrix.size", "1").replace("%", "%%").replace("import Matrix\n", "%simport Dict\n")



def lock(t):
    """an empty "firmiana" object makes a Firmiana project: `install` of a package without .fmn modules writes firmiana.lock too"""
    name = "firmiana-lang/probe"; at = {}
    for vsn in ("1.0.0", "1.0.1", "1.0.2"):
        files = package(name, {"Probe.elm": LIB.replace("Lib", "Probe") % ("", "1")}, version=vsn); at[vsn] = (t.remote.publish(name, files, vsn), g.tree_hash(files))
    for i, (args, vsn, text) in enumerate((([], "1.0.2", "{}"), (["1.0.2"], "1.0.2", "{ }"), (["1.0.1"], "1.0.1", "{\n    }"))):
        what = " ".join(["install", name] + args) + ", \"firmiana\": " + " ".join(text.split())
        d = t.app("lock%d" % i, {"Main.elm": g.MAIN.replace("Matrix", "Probe").replace("Probe.size", "Probe.x")}); manifest, file = os.path.join(d, "elm.json"), os.path.join(d, "firmiana.lock")
        old = open(manifest).read(); open(manifest, "w").write(re.sub(r'"firmiana": \{\}', lambda _: '"firmiana": ' + text, old))
        t.case(what, ["install", name] + args, d, 0, ["Success!"])
        j = json.load(open(manifest)); entry = json.load(open(file))["packages"].get(name) if os.path.exists(file) else None
        t.say(j["dependencies"]["direct"].get(name) == vsn and j.get("firmiana") == {}, what + ": elm.json", j)
        t.say(entry == {"version": vsn, "source": "git+https://github.com/" + name, "commit": at[vsn][0], "tree": at[vsn][1]}, what + ": firmiana.lock", entry)
        t.case(what + ": make --locked", ["make", "src/Main.elm", "--output=main.js", "--locked"], d, 0)
    keeps_json(t, name, at)


def keeps_json(t, name, at):
    """INTEG-40: elm/json, direct or indirect before an `install`, stays so; else Elm refuses the elm.json it wrote itself"""
    bare = g.MAIN.replace("import Matrix\n", "").replace("Matrix.size", "1")

    def console(folder, main, firmiana):
        j = json.loads(json.dumps(g.APP)); j["dependencies"] = {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}}
        if firmiana: j["firmiana"] = {}
        return t.write(folder, {"elm.json": json.dumps(j, indent=4), "src/Main.elm": main})

    for folder, pkg, main in (("json-git", name, g.MAIN.replace("Matrix", "Probe").replace("Probe.size", "Probe.x")), ("json-url", "elm/url", bare)):
        what = "elm/json indirect, install " + pkg
        d = console(folder, main, True)
        t.case(what, ["install", pkg], d, 0, ["Success!"])
        deps = json.load(open(os.path.join(d, "elm.json")))["dependencies"]
        t.say(deps["indirect"].get("elm/json") == "1.1.3" and pkg in deps["direct"], what + ": elm/json is still a dependency", deps)
        if pkg == name:
            file = os.path.join(d, "firmiana.lock")
            entry = json.load(open(file))["packages"].get(name) if os.path.exists(file) else None
            t.say(entry == {"version": "1.0.2", "source": "git+https://github.com/" + name, "commit": at["1.0.2"][0], "tree": at["1.0.2"][1]}, what + ": firmiana.lock", entry)
        shutil.rmtree(os.path.join(d, "elm-stuff"), ignore_errors=True)
        t.case(what + ": make without elm-stuff", ["make", "src/Main.elm", "--output=main.js"], d, 0)
        # REPL-BITS: `uninstall` (no command of its own: the playground's Remove) keeps elm/json where it was too
        open(os.path.join(d, "src", "Main.elm"), "w").write(bare)
        t.case(what + ", uninstall", ["__playground-compile", "4096", "__remove", pkg], d, 0, ["Success!"])
        deps = json.load(open(os.path.join(d, "elm.json")))["dependencies"]
        t.say(deps == {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}}, what + ", uninstall: elm/json is where it was", deps)
    # REPL-BITS: recordIfThere cannot read elm.json back: a folder of "source-directories" goes while `install` asks
    j = json.loads(json.dumps(g.APP)); j["source-directories"] = ["src", "extra"]; j["firmiana"] = {}
    d = t.write("read-back", {"elm.json": json.dumps(j, indent=4), "src/Main.elm": bare, "extra/x": ""})
    rc, text = t.answer([t.exe, "install", name], d, lambda: shutil.rmtree(os.path.join(d, "extra")))
    words = " ".join(text.split())
    t.say(rc == 1 and "I did not write firmiana.lock: I cannot read elm.json back." in words and not os.path.exists(os.path.join(d, "firmiana.lock")),
          "install, elm.json cannot be read back: the message, a failing exit code, no firmiana.lock", "exit %d\n%s" % (rc, text))
    # a package that needs elm/json: the dependencies Elm 0.19.3 writes
    ours, elm = console("json-ours", bare, False), console("json-elm", bare, False)
    t.case("elm/json indirect, install elm/browser", ["install", "elm/browser"], ours, 0, ["Success!"])
    rc, text = t.run([os.path.join(e1smoke.W, "bin", "elm0193"), "install", "elm/browser"], elm)
    x, y = [json.load(open(os.path.join(d, "elm.json"))) for d in (ours, elm)]
    t.say(rc == 0 and "elm/browser" in y["dependencies"]["direct"] and x == y, "install elm/browser: the elm.json of Elm 0.19.3", "%d %s\n%s\n%s" % (rc, text, x, y))


def mixed(t):
    t.remote.publish("alice/kit", package("alice/kit", KIT, {"elm/bytes": "1.0.0 <= v < 2.0.0"}, exposed=["Kit"]), "1.0.0")
    t.remote.publish(LAZY, lazy_files(), "1.0.0")
    # elm/bytes is an indirect dependency; the application's own FileSystem has the text for its elm.json
    d = t.app("app", {"Main.fmn": KIT_MAIN}, {"alice/kit": "1.0.0", LAZY: "1.0.0"}, {"elm/bytes": "1.0.8"})
    t.targets(d, KIT_OUT)
    # nothing is taken from the build to C before it: not the packages' objects, not the packages that only it may import
    shutil.rmtree(os.path.join(d, "elm-stuff"))
    t.case("make to JavaScript, no build before it", ["make", "src/Main.fmn", "--output=main.js"], d, 0)
    e = t.app("indirect", {"Main.elm": BYTES_MAIN % ""}, {}, {"elm/bytes": "1.0.8"}); e_main = os.path.join(e, "src", "Main.elm")
    t.case("make to C", ["make", "src/Main.elm", "--output=main.c"], e, 0)
    open(e_main, "w").write(BYTES_MAIN % "import Bytes\n")
    t.case("JavaScript after C: an indirect dependency is not for the program", ["make", "src/Main.elm", "--output=main.js"], e, 1, ["MODULE NOT FOUND", "import Bytes"])
    t.remote.publish("alice/level", package("alice/level", LEVEL), "1.0.0")
    d = t.app("level", {"Main.fmn": program(["Level exposing (Level(..))"], ["String.join \",\" Level.names", "Level.toString (Level.choose Low High)", "if Low < High then \"less\" else \"more\""])}, {"alice/level": "1.0.0"})
    t.targets(d, "Low,High\nHigh\nless\n", js=False)


def by_module(v):
    """a result with the module reports of its output sorted. Elm orders them by the files' modification times (Reporting.Error.toDoc),
    and each compiler unpacks its own copy of the package, so the two times of two modules can be equal or not (RELEASE-1)."""
    parts = re.split(r"\n +\S+  \u2191\n=+o=+o=+\n +\u2193  \S+\n|\n(?=-- |This is a problem)", v[2])
    return (v[0], v[1], sorted(p.strip() for p in parts))


def errors(t):
    for i, (name, (modules, exposed, has)) in enumerate(ERRORS.items()):
        t.remote.publish("alice/lib", package("alice/lib", modules, exposed=exposed), "1.0.0")
        shutil.rmtree(os.path.dirname(t.cached("alice/lib")), ignore_errors=True)
        d = t.app("app%d" % i, {"Main.elm": g.MAIN.replace("Matrix", "Lib").replace("Lib.size", "Lib.x")}, {"alice/lib": "1.0.0"})
        t.case(name, ["make", "src/Main.elm", "--output=main.js"], d, 1, has, hasnt=["Success"])
        if name in ("a type error", "an extern"):
            t.case(name + ", to C", ["make", "src/Main.elm", "--output=main.c"], d, 1, has)
    # an error in the overlay's way of `install`: elm.json stays
    t.remote.publish("alice/lib", package("alice/lib", ERRORS["a type error"][0]), "1.0.0")
    shutil.rmtree(os.path.dirname(t.cached("alice/lib")), ignore_errors=True)
    d = t.app("install", {"Main.elm": g.MAIN}); before = json.load(open(os.path.join(d, "elm.json")))
    t.case("install of a package with an error", ["install", "alice/lib", "1.0.0"], d, 1, ["TYPE MISMATCH", "src/Lib.fmn"])
    t.say(json.load(open(os.path.join(d, "elm.json"))) == before, "elm.json is as before")


TESTS = """module ExtraTest exposing (suite)

import Expect
import LList.Extra as Extra
import Test exposing (Test, test)


suite : Test
suite =
    test "take" (\\_ -> Expect.equal [ 1, 1 ] (Extra.toList (Extra.take 2 (Extra.repeat 1))))
"""


def folder(t):
    d = t.write("pkg", lazy_files())
    t.case("make", ["make"], d, 0)
    t.case("make again", ["make"], d, 0)
    t.case("make --docs", ["make", "--docs=docs.json"], d, 0)
    docs = json.load(open(os.path.join(d, "docs.json"))) if os.path.exists(os.path.join(d, "docs.json")) else []
    types = {v["name"]: v["type"] for m in docs for v in m["values"]}
    t.say([m["name"] for m in docs] == ["LList.Extra"] and types.get("take") == "Basics.Int -> LList.LList a -> LList.LList a", "docs.json: LList.Extra, take", types)
    t.case("make FILE", ["make", "src/LList/Extra.fmn", "--output=/dev/null"], d, 0, ["Success!"])
    if t.k == "new" and "There is no publish command." in t.run([t.exe, "publish"], d)[1]:      # INTEG-40B: the self-hosted compiler has none
        t.lacks.add("publish is refused"); t.lines.append("     publish is refused: this compiler has no publish command")
    else: t.case("publish is refused", ["publish"], d, 1, ["FIRMIANA PACKAGE", "It has a .fmn module"])
    extra = os.path.join(d, "src", "LList", "Extra.fmn"); good = open(extra).read()
    open(extra, "w").write(good.replace("import Lazy exposing", "import Lzy exposing", 1))
    t.case("a wrong import", ["make"], d, 1, ["MODULE NOT FOUND", "src/LList/Extra.fmn", "import Lzy"])
    open(extra, "w").write(good + "\n\nwrong : Int\nwrong =\n    \"\"\n")
    t.case("a type error", ["make"], d, 1, ["TYPE MISMATCH", "src/LList/Extra.fmn"])
    open(extra, "w").write(good)
    t.write_old = os.path.join(d, "src", "Old.elm"); open(t.write_old, "w").write("module Old exposing (y)\n\nimport Vector\n\n\ny : Int\ny =\n    1\n")
    t.case("a .elm module of the package gets no Vector", ["make", "src/Old.elm", "--output=/dev/null"], d, 1, ["MODULE NOT FOUND", "import Vector"])
    os.remove(t.write_old)
    # every module that only Firmiana has, the kernel ones too (Concurrent, Bits), compiles in a package
    k = t.write("kit", package("alice/kit", KIT, {"elm/bytes": "1.0.0 <= v < 2.0.0"}, exposed=["Kit"]))
    t.case("make, the kit", ["make", "--docs=docs.json"], k, 0)
    # tests: a suite and an expectation
    j = json.loads(lazy_files()["elm.json"]); j["test-dependencies"] = {"elm-explorations/test": "2.0.0 <= v < 3.0.0"}
    e = t.write("tested", dict(lazy_files(), **{"elm.json": json.dumps(j, indent=4), "tests/ExtraTest.elm": TESTS,
                                                "src/LList/Extra.fmn": good + "\n\n{-# EXPECT toList (take 1 (repeat 3)) == [ 3 ] #-}\n"}))
    t.case("test", ["test", "--seed=1"], e, 0, ["TEST RUN PASSED", "Passed: 1"])


def site(t, certs):
    """diff and bump: lazy-list 1.0.0 is on the site; the project has one more function"""
    published = t.write("published", lazy_files())
    t.case("make --docs of the published version", ["make", "--docs=docs.json"], published, 0)
    cache = os.path.join(e1smoke.HOME_SRC, "packages")
    s = winnet.Site(cache, [("elm/core", "1.0.5"), ("elm/json", "1.1.3")]); f = lazy_files()
    s.add(LAZY, "1.0.0", winnet.archive("lazy-list-1.0.0/", sorted([("src/", b""), ("src/LList/", b"")] + list(f.items()))), f["elm.json"], open(os.path.join(published, "docs.json"), "rb").read())
    s.news = [LAZY + "@1.0.0"]; s.base = pkgcmds.e1build.kernels.mkhome.read_registry(os.path.join(cache, "registry.dat"))[0]
    known = json.loads(s.files["/all-packages"]); known[LAZY] = ["1.0.0"]; s.files["/all-packages"] = json.dumps(known).encode()
    server = winnet.Server(certs.context("good"), site=s)
    trust = os.path.join(t.d, "trust"); os.makedirs(trust); shutil.copy(os.path.join(certs.d, "ca.pem"), trust)
    env = dict(t.env, https_proxy="http://127.0.0.1:%d" % server.port, SYSTEM_CERTIFICATE_PATH=trust, PKGCMDS_CA=os.path.join(certs.d, "ca.pem"))
    if t.k == "new": env["LD_PRELOAD"] = os.path.join(certs.d, "cainfo.so")
    t.case("diff, nothing changed", ["diff"], published, 0, ["No API changes detected, so this is a PATCH change."], env=env)
    f["src/LList/Extra.fmn"] = f["src/LList/Extra.fmn"].replace(b", foldl, toList\n", b", foldl, toList, next\n", 1).replace(b"@docs foldl, toList", b"@docs foldl, toList, next", 1) + b"""

{-| The tail's head. -}
next : LList a -> Maybe a
next list =
    head (drop 1 list)
"""
    d = t.write("changed", f)
    t.case("diff, a function more", ["diff"], d, 0, ["This is a MINOR change.", "next : LList.LList a -> Maybe.Maybe a"], env=env)
    t.case("bump", ["bump"], d, 0, ["MINOR", "1.0.0 => 1.1.0"], env=env)
    t.say(json.load(open(os.path.join(d, "elm.json")))["version"] == "1.1.0", "elm.json has the version 1.1.0")


def output_hash(f, who):
    """of a built file without its version lines; of C also without the embedded runtime, while identity-expect.txt has a RUNTIME line"""
    data = open(f, "rb").read()
    if f.endswith(".c"): data = runtime_cut.cut(data.decode(errors="surrogateescape"), who).encode(errors="surrogateescape")
    return hashlib.sha256(re.sub(rb"(?m)^.*(firmiana|fmn) [0-9a-f]{7,}.*$", b"", data)).hexdigest()


def elm(t, ref):
    """an Elm package, as a dependency (two that build, one that does not) and as the project: as REF"""
    if not os.path.exists(ref): t.lines.append("     no %s: Elm packages are not compared" % ref); return
    good = package("alice/lib", {"Lib.elm": "module Lib exposing (x)\n\n{-| @docs x -}\n\nimport Two\n\n\n{-| x -}\nx : Int\nx =\n    Two.y\n", "Two.elm": "module Two exposing (y)\n\n\ny : Int\ny =\n    1\n"}, exposed=["Lib"])
    vector = package("alice/vec", {"Vec.elm": "module Vec exposing (v)\n\nimport Vector\n\n\nv : Int\nv =\n    Vector.length (Vector.fromList [ 1, 2 ])\n"})
    broken = package("alice/bad", {"Bad.elm": LIB.replace("Lib", "Bad") % ("import LList\n", "1")})
    for name, files in (("alice/lib", good), ("alice/vec", vector), ("alice/bad", broken)): t.remote.publish(name, files, "1.0.0")
    got = {}
    for who, exe in (("new", t.exe), ("ref", ref)):
        t.home = e1smoke.fresh_home(os.path.join(t.d, "home-" + who)); env = dict(t.env, ELM_HOME=t.home); out = []
        for dep, module, value in (("alice/lib", "Lib", "x"), ("alice/vec", "Vec", "v"), ("alice/bad", "Bad", "x")):
            a = t.app("app", {"Main.elm": g.MAIN.replace("Matrix.size", "%s.%s" % (module, value)).replace("Matrix", module)}, {dep: "1.0.0"})
            for args in (["--output=main.js"], ["--output=main.c"], ["--optimize", "--output=main.js"]):
                out.append((dep, args, t.run([exe, "make", "src/Main.elm"] + args, a, env=env)))
                f = os.path.join(a, args[-1][9:]); out.append(output_hash(f, who) if os.path.exists(f) else None)
        p = t.write("package", good)
        for args in (["make"], ["make", "--docs=docs.json"], ["make", "src/Lib.elm", "--output=/dev/null"], ["make", "src/Lib.elm", "--output=lib.js"]): out.append((args, t.run([exe] + args, p, env=env)))
        out.append(sorted(os.path.relpath(os.path.join(r, f), p) for r, _, fs in os.walk(p) for f in fs)); out.append(open(os.path.join(p, "docs.json"), "rb").read())
        got[who] = out
    odd = [(a, b) for a, b in zip(got["new"], got["ref"]) if a != b]
    died = [(who, x[:-1]) for who in got for x in got[who] if isinstance(x, tuple) and isinstance(x[-1], tuple) and crashed("t5/fmnpkg", x[-1][0])]
    odd = died + odd
    t.say(not odd and len(got["new"]) == len(got["ref"]) > 20, "Elm packages: %d results equal to %s" % (len(got["ref"]), os.path.basename(ref)), odd[:2])


def lsp(t):
    import lsp_client as c
    d = t.write("pkg", lazy_files()); extra = os.path.join(d, "src", "LList", "Extra.fmn"); good = open(extra).read()
    s = c.Server(t.exe, t.env, d); s.initialize()
    try:
        s.open(extra); got = s.diagnostics()
        t.say(not c.nonempty(got), "lsp: no diagnostics on the package", got)
        hover = json.dumps(s.hover(extra, "takeWhile isGood"))
        t.say("LList a -> LList a" in hover, "lsp: hover", hover)
        there = json.dumps(s.goto(extra, "makeLazy ("))
        t.say("Lazy.elm" in there, "lsp: go to a definition of a module that only Firmiana has", there)
        c.write(extra, good + "\n\nwrong : Int\nwrong =\n    \"\"\n"); s.save(extra); got = s.diagnostics()
        t.say("TYPE MISMATCH" in json.dumps(got), "lsp: a type error is a diagnostic", got)
    finally:
        s.stop()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--new"); ap.add_argument("--work"); ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--elm-ref", default=os.path.join(e1smoke.W, "bin", "elmficPOST57")); ap.add_argument("--only", default="app,lock,mixed,errors,folder,site,elm,lsp")
    a = ap.parse_args(); start = time.time()
    for k in list(os.environ):
        if k.lower() in ("http_proxy", "https_proxy", "all_proxy", "no_proxy"): del os.environ[k]
    work = os.path.abspath(a.work or tempfile.mkdtemp(prefix="fmnpkgcmds.")); os.makedirs(work, exist_ok=True); only = a.only.split(",")
    exes = {"ref": os.path.abspath(a.compiler)}
    if a.new: exes["new"] = os.path.abspath(a.new)
    certs = None
    if "site" in only:
        certs = winnet.Certs(os.path.join(work, "certs"))
        if a.new:
            open(os.path.join(certs.d, "cainfo.c"), "w").write(pkgcmds.CAINFO)
            subprocess.run(["gcc", "-shared", "-fPIC", "-w", "cainfo.c", "-o", "cainfo.so", "-ldl"], cwd=certs.d, check=True)
    calls = {"app": app, "lock": lock, "mixed": mixed, "errors": errors, "folder": folder, "site": lambda t: site(t, certs), "elm": lambda t: elm(t, os.path.abspath(a.elm_ref)), "lsp": lsp}

    def one(name, k):
        t = Part(name, k, exes[k], work)
        try: calls[name](t)
        except Exception as e:
            import traceback
            t.say(False, "stopped: %r" % e, traceback.format_exc())
        return t

    jobs = [(n, k) for n in calls if n in only for k in exes if not (n == "lsp" and k == "new")]
    with ThreadPoolExecutor(a.j) as pool: parts = list(pool.map(lambda j: one(*j), jobs))
    count = bad = 0
    for t in parts:
        print("\n".join(t.lines), flush=True); bad += t.bad; count += sum(l.startswith(("ok ", "FAIL")) for l in t.lines)
    for r in parts:
        for n in parts:
            if r.name == n.name and (r.k, n.k) == ("ref", "new"):
                for x, y in zip(*[[v for v in p.results if v[0] not in r.lacks | n.lacks] for p in (r, n)]):
                    x, y = [(v[0], v[1], pkgcmds.known(v[2])) for v in (x, y)]
                    same = x == y or (x[0] == "errors in two modules" and by_module(x) == by_module(y))
                    count += 1; bad += not same
                    print("%s %s: both compilers equal: %s" % ("ok  " if same else "FAIL", r.name, x[0]) + ("" if same else "\n%s\n---\n%s" % (x, y)))
    print("fmnpkgcmds: %d checks, %d failed (%d s)" % (count, bad, time.time() - start))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
