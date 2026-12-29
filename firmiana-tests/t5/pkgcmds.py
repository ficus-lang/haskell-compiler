#!/usr/bin/env python3
"""pkgcmds.py --new EXE --ref EXE [--work DIR] [--only install,diff,bump,gui]
WIN-D4a: `fmn install`, `diff`, `bump` and `gui`: the self-hosted compiler (NEW) against the Haskell one (REF): exit code, stdout, stderr and
the files written, byte for byte. winsmoke.py has a short form of the first three with fmn.exe under Wine (packages() below).

Nothing leaves this computer: every command gets a proxy that answers for package.elm-lang.org and github.com from winnet.Site: the packages of
elm-home-difftest, and test/shapes, test/picky and test/late, made here. What the two compilers asked the site for is compared too. Haskell's TLS takes the root
of winnet.Certs from SYSTEM_CERTIFICATE_PATH; libcurl has no such variable, so NEW runs with a library before it that sets CURLOPT_CAINFO.

gui  a made-up share/firmiana/gui-host (a shell script) and gui-native (the smallest library that links), as guicmd/run.py and guiapp/run.py have them.
     Those two, with --elm NEW, are the larger test of it.
The gate step fixedpoint runs this file through e1smoke.py (part commands)."""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1build
import e1smoke
import winnet

ROOT = e1build.ROOT
LIMIT = [900]      # seconds of a run; a case that must not wait sets it lower (WIN-D4c)
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "900"]

APP = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
       "test-dependencies": {"direct": {"elm/time": "1.0.0"}, "indirect": {"elm/random": "1.0.0"}}}
SHAPES = """module Shapes exposing (Shape(..), Pair, area, pair, both%(more)s)

{-| Shapes.

@docs Shape, Pair, area, pair, both%(more)s

-}


{-| A shape. -}
type Shape
    = Circle Float
    | Square %(square)s


{-| Two things. -}
type alias Pair %(a)s %(b)s =
    { first : %(a)s, second : %(b)s }


{-| %(say)s -}
area : Shape -> Float
area shape =
    case shape of
        Circle r ->
            3 * r * r

        Square %(pattern)s ->
            a * a


{-| Make one. -}
pair : %(a)s -> %(b)s -> Pair %(a)s %(b)s
pair first second =
    { first = first, second = second }


{-| Of comparable things. -}
both : List %(c)s -> ( %(c)s, Int ) -> Maybe { r | x : %(c)s } -> List %(c)s
both list ( one, _ ) _ =
    one :: list
%(end)s"""
DOUBLE = """

{-| New. -}
double : number -> number
double n =
    n * 2
"""
EXTRA = """module Shapes.Extra exposing (Colour(..), name)

{-| More.

@docs Colour, name

-}


{-| A colour. -}
type Colour
    = Red
    | Green


{-| Its name. -}
name : Colour -> String
name _ =
    "λ"
"""
BASE = dict(more="", square="Float", pattern="a", a="a", b="b", c="comparable", say="The area.", end="")
# the published versions, oldest first, and what the project of a case is instead
VERSIONS = {"1.0.0": (BASE, False), "1.1.0": (dict(BASE, more=", double", end=DOUBLE), False),
            "2.0.0": (dict(BASE, square="Float Float", pattern="a _", more=", double", end=DOUBLE), True)}
LAST = VERSIONS["2.0.0"][0]
LOCAL = {"same": (dict(LAST, a="left", b="right", say="Another text."), True), "more": (dict(LAST, more=", double, triple", end=DOUBLE + DOUBLE.replace("double", "triple")), True),
         "less": (dict(LAST, more="", end=""), False), "changed": (dict(LAST, c="a"), True), "broken": (dict(LAST, end=DOUBLE + "\n\nwrong : Int\nwrong =\n    \"\"\n"), True)}


def known(text):
    """What is known to differ, taken out. The HTTP library's own words when there is no connection (docs/notes/WIN-D.md, D2: libcurl's and
    http-client's). An exception that nobody catches: GHC prints the program's name (the self-hosted one with its folder, a copy under TOP/bin), and where it was thrown"""
    text = re.sub(r"(?m)^(    )(InternalException \(HostCannotConnect .*|Could not connect to server|SSL connect error)$", r"\1(no connection)", text)
    text = re.sub(r"(Verifying dependencies \(\d+/\d+\)|Compiling \(\d+\))\r?", "", text)      # the progress depends on the threads
    text = re.sub(r"\nHasCallStack backtrace:\n(  .*\n)*", "\n", text)
    names = "|".join(re.escape(n) for n in sorted(PROGRAMS, key=len, reverse=True)) or "(?!)"
    return re.sub(r"(?m)(^|(?<=in a solid way\.))(?:\S*[/\\])?(?:%s)(?:\.exe)?: " % names, "PROGRAM: ", text).rstrip("\n")


# the names that GHC prints for the programs under test: the real base names of their files (with and without .exe); `fmn` is the name that gui() gives its copies
PROGRAMS = {"fmn"}


def use_programs(*paths):
    """call this with the paths of the executables before known() is used: no list of names that the queue's binary may be missing from"""
    for p in paths:
        b = os.path.basename(p); PROGRAMS.add(b); PROGRAMS.add(b[:-4] if b.lower().endswith(".exe") else b)


def package_json(name, version, modules, deps):
    return {"type": "package", "name": name, "summary": "A test", "license": "BSD-3-Clause", "version": version, "exposed-modules": modules, "elm-version": "0.19.0 <= v < 0.20.0",
            "dependencies": deps, "test-dependencies": {}}


def write_shapes(d, version, values, extra, name="test/shapes"):
    shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src", "Shapes"))
    open(os.path.join(d, "src", "Shapes.elm"), "w").write(SHAPES % values)
    if extra: open(os.path.join(d, "src", "Shapes", "Extra.elm"), "w").write(EXTRA)
    json.dump(package_json(name, version, ["Shapes"] + (["Shapes.Extra"] if extra else []), {"elm/core": "1.0.0 <= v < 2.0.0"}), open(os.path.join(d, "elm.json"), "w"), indent=4)
    open(os.path.join(d, "LICENSE"), "w").write("BSD\n"); open(os.path.join(d, "README.md"), "w").write("# Shapes\n")


def site_for(work, make_docs):
    """the site; make_docs(project) runs `make --docs=docs.json` there"""
    cache = os.path.join(e1smoke.HOME_SRC, "packages")
    have = [(a + "/" + p, v) for a in ("elm", "elm-explorations") if os.path.isdir(os.path.join(cache, a)) for p in sorted(os.listdir(os.path.join(cache, a))) for v in sorted(os.listdir(os.path.join(cache, a, p)))
            if os.path.isdir(os.path.join(cache, a, p, v, "src"))]
    site = winnet.Site(cache, have); mine = []
    # the solver asks for the elm.json of older versions too: those that are not in the cache get one that is
    for author, project, newest, older in e1build.kernels.mkhome.read_registry(os.path.join(cache, "registry.dat"))[1]:
        name = author.decode() + "/" + project.decode(); near = sorted(v for n, v in have if n == name)
        for v in [".".join(map(str, x)) for x in [newest] + list(older)] if near else []:
            j = json.load(open(os.path.join(cache, name, near[0], "elm.json"))); j["version"] = v
            site.files.setdefault("/packages/%s/%s/elm.json" % (name, v), json.dumps(j).encode())
    for version, (values, extra) in VERSIONS.items():
        d = os.path.join(work, "published", version); write_shapes(d, version, values, extra); make_docs(d)
        files = sorted((os.path.relpath(os.path.join(w, f), d), open(os.path.join(w, f), "rb").read()) for w, dirs, fs in os.walk(d) if "elm-stuff" not in w for f in fs if f != "docs.json")
        site.add("test/shapes", version, winnet.archive("shapes-%s/" % version, [("src/", b""), ("src/Shapes/", b"")] + files), dict(files)["elm.json"], open(os.path.join(d, "docs.json"), "rb").read())
        mine.append("test/shapes@" + version)
    for name, deps in (("test/picky", {"elm/core": "1.0.0 <= v < 2.0.0", "elm/json": "2.0.0 <= v < 3.0.0"}), ("test/late", {"elm/core": "1.0.0 <= v < 2.0.0"})):
        j = json.dumps(package_json(name, "1.0.0", ["Late"], deps)).encode()
        site.add(name, "1.0.0", winnet.archive(name[5:] + "-1.0.0/", [("elm.json", j), ("LICENSE", b"BSD\n"), ("README.md", b"#\n"), ("src/", b""), ("src/Late.elm", b"module Late exposing (late)\n\n{-| @docs late -}\n\n\n{-| Late. -}\nlate : Int\nlate =\n    1\n")]), j, b"[]")
        mine.append(name + "@1.0.0")
    known = json.loads(site.files["/all-packages"])
    for m in mine: known.setdefault(m.split("@")[0], []).append(m.split("@")[1])
    site.files["/all-packages"] = json.dumps(known).encode()
    site.news = mine[::-1]; site.base = e1build.kernels.mkhome.read_registry(os.path.join(cache, "registry.dat"))[0]
    return site


def packages(say, run, keys, work, certs, only, short=False, shown=lambda k, text: text):
    """run(key, args, cwd, home, proxy port, stdin) -> (exit code, stdout, stderr); keys: (the compiler to test, the Haskell one); shown(key, text): a text
    without what may differ (paths on Windows)"""
    shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    ref = keys[1]
    def docs(d):
        got = run(ref, ["make", "--docs=docs.json"], d, homes[ref], 9, b"")
        if got[0]: sys.exit("pkgcmds: no docs.json\n" + got[2])
    homes = {k: e1smoke.fresh_home(os.path.join(work, "home", k)) for k in keys}
    site = site_for(work, docs)
    servers = {k: winnet.Server(certs.context("good"), site=site) for k in keys}
    number = [0]

    def files(d):
        """not what depends on time or on the version of a compiled file"""
        return {os.path.relpath(os.path.join(w, f), d): open(os.path.join(w, f), "rb").read() for w, _, fs in os.walk(d) if "elm-stuff" not in w for f in fs if not f.startswith("artifacts") and f != "lock"}

    def case(name, args, make, code, has, stdin=b"", home=None, online=True, changed=None, built=False, limit=900):
        """make(directory) writes the project; has: a text that the output must have; changed: whether elm.json must be another one afterwards;
        built: `make` first (not needed since WIN-D4c: `diff` in a package that was never built waited for ever, in Elm 0.19.3 too: it held the lock of the package
        home and Details.load asked for it again); limit: seconds that a run of the command may take"""
        number[0] += 1; got = {}; LIMIT[0] = limit
        for k in keys:
            d = os.path.join(work, "case%02d" % number[0], k); make(d); h = homes[k]
            if home == "empty": h = os.path.join(work, "case%02d" % number[0], "home", k); os.makedirs(h)
            if built: run(k, ["make"], d, h, servers[k].port, b"")
            before = files(d); servers[k].seen.clear()
            rc, out, err = run(k, args, d, h, servers[k].port if online else winnet.free_port(), stdin)
            after = files(d)
            paths = ((d, "DIR"), (h, "HOME"), (d.replace("/", "\\"), "DIR"), (h.replace("/", "\\"), "HOME"))
            texts = []
            for t in (out, err):
                t = shown(k, known(t.replace("\r\n", "\n")))
                for p, n in paths: t = t.replace(p, n)
                texts.append(t)
            asked = sorted(set(re.sub("^(GET|POST) https?://[^/]*", r"\1 ", s) for s in servers[k].seen if not s.startswith("CONNECT")))
            got[k] = (rc, texts[0], texts[1], after, files(h) if home == "empty" else {}, asked, before != after)
        LIMIT[0] = 900
        a, b = got[keys[0]], got[ref]
        names = ["exit code", "stdout", "stderr", "the project's files", "the package home", "what the site was asked", "changed"]
        odd = [n for n, x, y in zip(names, a, b) if x != y]
        right = b[0] == code and has in " ".join((b[1] + " " + b[2]).split()) and (changed is None or b[6] == changed)
        detail = "differs: %s\n" % ", ".join(odd) + "\n".join("%s exit %d\n%s%s\nasked: %s" % (k, g[0], g[1][-1500:], g[2][-1500:], g[5]) for k, g in got.items())
        for i in (3, 4): detail += "\n" + " ".join(sorted(f for f in set(a[i]) | set(b[i]) if a[i].get(f) != b[i].get(f)))[:600]
        say(not odd and right, "%s: exit %d, equal%s" % (name, code, "" if right else " (but not what this case is about)"), detail)

    def app(d, **more):
        shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src")); json.dump(dict(APP, **more), open(os.path.join(d, "elm.json"), "w"), indent=4)
        open(os.path.join(d, "src", "Main.elm"), "w").write("module Main exposing (main)\n\n\nmain =\n    Platform.worker { init = \\() -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n")
    def nothing(d): shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    def shapes(which, version="2.0.0", name="test/shapes"): return lambda d: write_shapes(d, version, *LOCAL[which], name=name)

    if "install" in only:
        case("install: a new package", ["install", "elm/html"], app, 0, "Success!", b"y\n", changed=True)
        case("install: one already there", ["install", "elm/core"], app, 0, "It is already installed!", changed=False)
        case("install: the answer n", ["install", "elm/html"], app, 0, "I did not change anything", b"n\n", changed=False)
        if not short:
            case("install: from indirect to direct", ["install", "elm/json"], app, 0, "Should I move it into \"direct\"", b"\n", changed=True)
            case("install: from test-dependencies", ["install", "elm/time"], app, 0, "\"test-dependencies\" field", b"Y\n", changed=True)
            case("install: from the indirect test-dependencies", ["install", "elm/random"], app, 0, "\"test-dependencies\" field", b"Y\n", changed=True)
            case("install: an unknown name", ["install", "elm/jsom"], app, 1, "elm/json")
            case("install: a version conflict", ["install", "test/picky"], app, 1, "test/picky", changed=False)
            case("install: an answer that is none, then yes", ["install", "elm/parser"], app, 0, "Must type 'y' for yes or 'n' for no", b"what\nyes\ny\n", changed=True)
            case("install: no answer", ["install", "elm/parser"], app, 1, "Would you like me", b"", changed=False)
            case("install: a package published just now", ["install", "test/late"], app, 0, "Success!", b"y\n", changed=True)
            case("install: an empty package home", ["install", "elm/html"], app, 0, "Success!", b"y\n", home="empty", changed=True)
            case("install: an empty package home, offline", ["install", "elm/html"], app, 1, "", home="empty", online=False, changed=False)
            case("install: offline, from the cache", ["install", "elm/html"], app, 0, "Success!", b"y\n", online=False, changed=True)
            case("install: offline, an unknown name", ["install", "elm/jsom"], app, 1, "elm/json", online=False)
            case("install: offline, a package that is not there", ["install", "0ui/elm-task-parallel"], app, 1, "", b"y\n", online=False, changed=False)
            case("install: a package project", ["install", "elm/json"], shapes("same"), 0, "Success!", b"y\n", changed=True)
            case("install: a package project, a version conflict", ["install", "test/picky"], shapes("same"), 1, "test/picky", changed=False)
            case("install: no elm.json", ["install", "elm/html"], nothing, 1, "NEW PROJECT?")
            case("install: no name", ["install"], app, 1, "")
            case("install: no elm.json, no name", ["install"], nothing, 1, "")
            for bad in ("html", "Elm/Html", "elm/html/1.0.0"): case("install: a name that is none, %s" % bad, ["install", bad], app, 1, "package")
            case("install: two names", ["install", "elm/html", "elm/json"], app, 1, "")
            case("install --help", ["install", "--help"], nothing, 0, "fmn install elm/http")

    if "diff" in only:
        case("diff: local against published, changed", ["diff"], shapes("less"), 0, "MAJOR", built=True)
        case("diff: no change", ["diff"], shapes("same"), 0, "No API changes", built=True)
        case("diff: a package that was never built (no elm-stuff), in time", ["diff"], shapes("less"), 0, "MAJOR", limit=240)
        case("diff: the same, with the other direction of change", ["diff"], shapes("more"), 0, "MINOR", limit=240)
        case("diff: two versions", ["diff", "test/shapes", "1.0.0", "2.0.0"], nothing, 0, "MAJOR")
        if not short:
            case("diff: local with more", ["diff"], shapes("more"), 0, "MINOR", built=True)
            case("diff: local, a type variable that is more general", ["diff"], shapes("changed"), 0, "", built=True)
            case("diff: local against one version", ["diff", "1.0.0"], shapes("same"), 0, "Shapes.Extra", built=True)
            case("diff: two versions of this package", ["diff", "1.0.0", "1.1.0"], shapes("same"), 0, "MINOR")
            case("diff: two versions, the newer first", ["diff", "test/shapes", "2.0.0", "1.1.0"], nothing, 0, "MAJOR")
            case("diff: elm/json", ["diff", "elm/json", "1.0.0", "1.1.3"], nothing, 0, "")
            case("diff: elm/http", ["diff", "elm/http", "1.0.0", "2.0.0"], nothing, 0, "MAJOR")
            case("diff: an unknown version", ["diff", "test/shapes", "1.0.0", "7.0.0"], nothing, 1, "7.0.0")
            case("diff: an unknown package", ["diff", "test/shape", "1.0.0", "2.0.0"], nothing, 1, "test/shapes")
            case("diff: a package that was never published", ["diff"], shapes("same", name="test/unheard"), 1, "")
            case("diff: an application", ["diff"], app, 1, "")
            case("diff: no elm.json", ["diff"], nothing, 1, "")
            case("diff: a local module that does not compile", ["diff"], shapes("broken"), 1, "TYPE MISMATCH", built=True)
            case("diff: offline", ["diff", "test/shapes", "1.0.0", "2.0.0"], nothing, 1, "", online=False)
            for bad in ("1.0", "1.0.0.0", "01.0.0", "one"): case("diff: a version that is none, %s" % bad, ["diff", bad], shapes("same"), 1, "version")
            case("diff --help", ["diff", "--help"], nothing, 0, "fmn diff elm/html 1.0.0 2.0.0")

    if "bump" in only:
        case("bump: minor", ["bump"], shapes("more"), 0, "2.1.0", b"y\n", changed=True)
        case("bump: a wrong version", ["bump"], shapes("same", "1.5.0"), 1, "1.5.0", changed=False)
        if not short:
            case("bump: patch", ["bump"], shapes("same"), 0, "2.0.1", b"\n", changed=True)
            case("bump: major", ["bump"], shapes("less"), 0, "3.0.0", b"y\n", changed=True)
            case("bump: from an older version", ["bump"], shapes("same", "1.1.0"), 0, "2.0.0", b"y\n", changed=True)
            case("bump: the answer n", ["bump"], shapes("less"), 0, "I did not change anything", b"n\n", changed=False)
            case("bump: never published, 1.0.0", ["bump"], shapes("same", "1.0.0", "test/unheard"), 0, "you are all set", changed=False)
            case("bump: never published, 3.1.4", ["bump"], shapes("same", "3.1.4", "test/unheard"), 0, "1.0.0", b"y\n", changed=True)
            case("bump: an application", ["bump"], app, 1, "", changed=False)
            case("bump: no elm.json", ["bump"], nothing, 1, "")
            case("bump: a module that does not compile", ["bump"], shapes("broken"), 1, "TYPE MISMATCH", changed=False)
            case("bump: offline", ["bump"], shapes("same"), 1, "", online=False, changed=False)
            case("bump --help", ["bump", "--help"], nothing, 0, "bump")


# the smallest gui-native that links: its `pack` writes the id and gui.json
STUB = r"""
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
  char json[4096]; FILE *o, *f; int c;
  if (argc != 7 || strcmp(argv[1], "pack")) return 64;
  if ((o = fopen(argv[4], "wb")) == NULL) return 73;
  fprintf(o, "%s\n", argv[6]);
  strcpy(json, argv[2]); strcpy(strrchr(json, '/') + 1, "gui.json");
  if ((f = fopen(json, "rb")) != NULL) while ((c = getc(f)) != EOF) putc(c, o);
  return fclose(o) ? 74 : 0;
}
"""
HOST = '#!/bin/sh\nfor a in "$@"; do printf "[%s]\\n" "$a"; done\necho to-stderr >&2\n[ -z "$FAKE_STDIN" ] || { read l; printf "stdin:%s\\n" "$l"; }\n[ -z "$FAKE_PIPE" ] || { kill -PIPE $$; echo alive; }\n[ -z "$FAKE_KILL" ] || kill -TERM $$\nexit ${FAKE_EXIT:-0}\n'
PAGE = "module Main exposing (main)\n\nimport Html\n\n\nmain =\n    Html.text \"\"\n"


def gui(say, exes, work, env):
    """exes: {key: program}, REF last; the keys are of one length, so that the paths are too (reports are filled to 80 columns)"""
    shutil.rmtree(work, ignore_errors=True)
    tops = {k: os.path.join(work, k) for k in exes}; homes = {}
    def put(path, text, mode=0o644): os.makedirs(os.path.dirname(path), exist_ok=True); open(path, "w").write(text); os.chmod(path, mode)
    for k, top in tops.items():
        os.makedirs(os.path.join(top, "bin")); shutil.copy(exes[k], os.path.join(top, "bin", "fmn")); homes[k] = e1smoke.fresh_home(os.path.join(work, "home", k))
        share = os.path.join(top, "share", "firmiana"); put(share + "/gui-host", HOST, 0o755)
        put(share + "/gui-host-services.txt", "dialog.open\nfile.read \n\nfile.write\r\n")
        os.makedirs(share + "/gui-native"); shutil.copy(os.path.join(ROOT, "runtime", "fmn_host.h"), share + "/gui-native"); put(top + "/stub.c", STUB)
        subprocess.run("gcc -w -fPIE -c stub.c -o stub.o && ar rcs share/firmiana/gui-native/libfmngui.a stub.o", shell=True, cwd=top, check=True)
        put(share + "/gui-native/link.txt", "{dir}/libfmngui.a -lm\n")
        put(top + "/p/src/Main.elm", PAGE)

    def case(name, args, code, has="", before=None, out=None, **more):
        got = {}
        for k, top in tops.items():
            if before: before(top)
            if out and os.path.exists(os.path.join(top, "p", out)): os.remove(os.path.join(top, "p", out))
            p = subprocess.run(CAP + [os.path.join(top, "bin", "fmn")] + args, cwd=os.path.join(top, "p"), env=dict(env(k, homes[k]), WASI_SDK_PATH="/nowhere", https_proxy="http://127.0.0.1:9", **more), capture_output=True)
            made = os.path.join(top, "p", out) if out else ""
            got[k] = (p.returncode,) + tuple(known(t.decode(errors="replace").replace(top, "TOP")) for t in (p.stdout, p.stderr)) + (open(made, "rb").read() if out and os.path.exists(made) else None,)
        a, b = got.values()
        right = b[0] == code and has in " ".join((b[1] + b[2]).split()) and (not out or (b[3] is not None) == (code == 0))
        say(a == b and right, "%s: exit %d, equal%s" % (name, code, "" if right else " (but not what this case is about)"), "\n".join("%s exit %d\n%s%s\n%s" % (k, g[0], g[1][-1500:], g[2][-1500:], g[3]) for k, g in got.items()))

    case("gui run: every argument goes to the host", ["gui", "run", "my page.html", "--size", "8x6", "--id", "a b", "--help", "--", "é λ", ""], 0, "[é λ] []")
    case("gui run: the host's exit code", ["gui", "run", "p.html"], 69, FAKE_EXIT="69")
    case("gui run: a host that a signal ends", ["gui", "run", "p.html"], -15, FAKE_KILL="1")
    case("gui run: SIGPIPE ends the host", ["gui", "run", "p.html"], -13, FAKE_PIPE="1")
    case("gui pack: the id of the name", ["gui", "pack", "p.html", "-o", "out/My App"], 0, "[--id] [my-app]")
    case("gui pack: --id", ["gui", "pack", "-o", "x", "--id=Other One", "p.html"], 0, "[--id] [Other One]")
    case("gui pack: NO APP ID", ["gui", "pack", "p.html", "-o", "___"], 1, "NO APP ID")
    for bad in ([], ["--help"], ["run", "--help"]): case("gui %s" % " ".join(bad), ["gui"] + bad, 0, "fmn gui pack PAGE.html")
    for bad in (["fly"], ["run"], ["pack", "p.html"], ["pack", "p.html", "-o", "x", "--b\"ad λ"]): case("gui %s: a bad command line" % " ".join(bad), ["gui"] + bad, 64, "fmn gui run PAGE.html")

    def manifest(settings): return lambda top: put(top + "/p/elm.json", json.dumps(dict(APP, dependencies={"direct": {"elm/core": "1.0.5", "elm/html": "1.0.1"}, "indirect": {"elm/json": "1.1.3", "elm/virtual-dom": "1.0.6"}}, firmiana={"gui": settings})))
    def service(name): return {"title": "λ", "ports": {"ask": {"service": "dialog.open", "reply": "r"}, "more": {"service": name, "reply": "s"}}}
    make = ["make", "src/Main.elm", "--output=my app.gui"]
    case("make x.gui: the services that the host has", make, 0, before=manifest(service("file.read")), out="my app.gui")
    case("make x.gui: one that it does not have", make, 1, "UNKNOWN GUI SERVICE", before=manifest(service("file.reed")), out="my app.gui")
    case("make x.gui: the beginning of one", make, 1, "UNKNOWN GUI SERVICE", before=manifest(service("file")), out="my app.gui")
    case("make x.gui: \"allow\" with a service", make, 0, before=manifest({"allow": ["file.read"]}), out="my app.gui")
    case("make x.gui: \"allow\" with an unknown one", make, 1, "file.reed", before=manifest({"allow": ["file.reed"]}), out="my app.gui")
    case("make x.gui: settings of another shape", make, 1, before=manifest({"ports": [1]}), out="my app.gui")

    case("gui run: a host that may not run", ["gui", "run", "p.html"], 1, "cannot run", before=lambda top: os.chmod(top + "/share/firmiana/gui-host", 0o644))
    def without(top):
        for f in ("gui-host", "gui-native/link.txt"):
            if os.path.exists(top + "/share/firmiana/" + f): os.remove(top + "/share/firmiana/" + f)
    case("gui run: no host", ["gui", "run", "p.html"], 1, "NO GUI HOST", before=without)
    case("gui pack: no host", ["gui", "pack", "p.html", "-o", "x"], 1, "NO GUI HOST", before=without)
    case("make x.gui: no gui-native", make, 1, "NO NATIVE GUI LIBRARY", before=lambda top: (manifest({})(top), without(top)), out="my app.gui")


CAINFO = r"""
#define _GNU_SOURCE
#include <curl/curl.h>
#include <dlfcn.h>
#include <stdlib.h>
/* curl_easy_perform with the root certificate of PKGCMDS_CA */
CURLcode curl_easy_perform(CURL *c) {
  CURLcode (*real)(CURL *) = (CURLcode (*)(CURL *))dlsym(RTLD_NEXT, "curl_easy_perform");
  curl_easy_setopt(c, CURLOPT_CAINFO, getenv("PKGCMDS_CA"));
  return real(c);
}
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--new", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--work"); ap.add_argument("--only", default="install,diff,bump,gui")
    a = ap.parse_args()
    work = os.path.abspath(a.work or tempfile.mkdtemp(prefix="pkgcmds.")); os.makedirs(work, exist_ok=True); only = a.only.split(",")
    exes = {"new": os.path.abspath(a.new), "ref": os.path.abspath(a.ref)}; use_programs(*exes.values())
    count = bad = 0

    def say(ok, text, detail=""):
        nonlocal count, bad
        count += 1; bad += not ok
        print(("ok   " if ok else "FAIL ") + text + ("" if ok or not detail else "\n" + detail[-5000:]), flush=True)

    for k in list(os.environ):
        if k.lower() in ("http_proxy", "https_proxy", "all_proxy", "no_proxy"): del os.environ[k]
    certs = winnet.Certs(os.path.join(work, "certs"))
    trust = os.path.join(work, "trust"); shutil.rmtree(trust, ignore_errors=True); os.makedirs(trust); shutil.copy(os.path.join(certs.d, "ca.pem"), trust)
    open(os.path.join(work, "cainfo.c"), "w").write(CAINFO)
    subprocess.run(["gcc", "-shared", "-fPIC", "-w", "cainfo.c", "-o", "cainfo.so", "-ldl"], cwd=work, check=True)

    def run(k, args, cwd, home, port, stdin=b""):
        env = dict(e1smoke.env_for(home), https_proxy="http://127.0.0.1:%d" % port)
        mine = ["LD_PRELOAD=" + os.path.join(work, "cainfo.so"), "PKGCMDS_CA=" + os.path.join(certs.d, "ca.pem"), "SYSTEM_CERTIFICATE_PATH=" + trust]
        p = subprocess.run(CAP[:-1] + [str(LIMIT[0])] + ["env"] + mine + [exes[k]] + args, cwd=cwd, env=env, input=stdin, capture_output=True)
        return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")

    if set(only) & {"install", "diff", "bump"}: packages(say, run, ("new", "ref"), os.path.join(work, "packages"), certs, only)
    if "gui" in only: gui(say, exes, os.path.join(work, "gui"), lambda k, home: e1smoke.env_for(home))
    print("pkgcmds: %d checks, %d failed" % (count, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
