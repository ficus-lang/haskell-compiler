#!/usr/bin/env python3
"""winsmoke.py --exe fmn.exe --ref FIRMIANA [--mingw CLANG] [--zlib DIR] [--work DIR] [--only layer,version,make,errors,net,packages,commands,gitpkg,gui,native,repl,reactor] [--real DIR] [--short] [--winhost DIR] [--native PARTS]
WIN-D: the self-hosted compiler on Windows (winbuild.py), run under Wine, against a Linux compiler of the same commit.

layer    wintest.c: the files, locks and processes of t5_win_*.c alone
version  `fmn version` and `--version`
make     hello and five programs of firmiana-tests/runall/suite.json to .js and .c: byte for byte equal. Three times: with nothing compiled
         yet, again (from its caches), and in a folder with a space and letters that are not ASCII in its path, with packages whose
         paths have more than 260 characters (the current directory itself cannot be so long on Windows)
errors   programs that do not compile: the report that is expected, exit code and text equal, apart from the separators in paths
net      winnet.c: t5_http.c with WinHTTP against the same file with libcurl: answers, redirects, broken ones, proxies, certificates
packages an empty package home, filled from a package site on this computer (winnet.py) through a proxy, HTTPS and a
         certificate of our own (no login: Wine does not take a 407 for HTTPS): a project with elm/json and elm/html, the output and every file of the packages equal; a bad
         certificate and packages with paths that Windows must not write are refused, and leave nothing behind
commands (WIN-D4a) `install`, `diff` and `bump` (pkgcmds.py) with the same site; `gui` without a host
gitpkg   (REG-R1) gitpkgcmds.py: install and make with packages from git (git.exe a stand-in that runs Linux git): text, firmiana.lock and the
         cached trees equal to the Linux compiler's, so the tree hashes are the same on Windows (all cases, also with --short)
gui      (WIN-D4c) `gui run` and `gui pack` with a fake host for Windows (wingui.py), `make --output=NAME.gui` without --target; --real DIR: apps made with the host's files
native   winnative.py: programs built (which compiler, which name), run and tested by fmn.exe; built again after a refusal (CHECK-FALLBACK)
repl     (WIN-D4b-4) winrepl.py: node.exe through PATH, scripts on a pipe against the Linux compiler, a console typed at (wincon.c)
reactor  (WIN-D4b-4) winreactor.py: requests against the Linux reactor, the Windows path rules, both loopback addresses, a port in use, Ctrl+C
--short (the gate step, winself.py): hello, and one program in the folder with a space; three programs that do not compile; one bad
         certificate, one hostile archive; commands: three of install, three of diff, two of bump; native: one name of the output, PATH and no compiler, the message for a .bat, run, test, a shim, Ctrl+C;
         repl: node, ten scripts, two consoles; reactor: the Windows names, both addresses, a port in use, Ctrl+C.
Each compiler has its own copy of elm-home-difftest (packages, nothing compiled); nothing here leaves this computer."""
import argparse, filecmp, glob, json, os, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1build
import e1smoke
import pkgcmds
import gitpkgcmds
import wingui
import winbuild
import winnative
import winnet
import winreactor
import winrepl

ROOT = e1build.ROOT
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "900"]
PROGRAMS = ["fibonacci", "bintree", "sievestream", "nbody", "wordfreq"]
ERRORS = {
    "Type": ("TYPE MISMATCH", "module Type exposing (main)\n\nimport Html\n\n\nmain =\n    Html.text (1 + \"é λ\")\n"),
    "Syntax": ("UNFINISHED LET", "module Syntax exposing (main)\n\nmain =\n    let x = 1\n"),
    "Name": ("NAMING ERROR", "module Name exposing (main)\n\nimport Html\nimport Sub.Other\n\n\nmain =\n    Html.text Sub.Other.missing\n"),
    "Import": ("MODULE NOT FOUND", "module Import exposing (main)\n\nimport Html\nimport Sub.Nothing\n\n\nmain =\n    Html.text \"\"\n"),
    "Wrong": ("MODULE NAME MISMATCH", "module Right exposing (main)\n\nimport Html\n\n\nmain =\n    Html.text \"\"\n"),
    "Deep": ("TYPE MISMATCH", "module Deep exposing (main)\n\nimport Html\nimport Sub.Bad\n\n\nmain =\n    Html.text Sub.Bad.x\n"),
}
ERROR_FILES = {"Sub/Other.elm": "module Sub.Other exposing (..)\n\n\nx =\n    1\n", "Sub/Bad.elm": "module Sub.Bad exposing (..)\n\n\nx : String\nx =\n    1\n"}
HELLO = e1smoke.HELLO
PROXIES = ("http_proxy", "https_proxy", "all_proxy", "no_proxy")
PAGE = """module Page exposing (main)

import Html
import Html.Attributes
import Json.Decode


main =
    Html.p [ Html.Attributes.class "x" ]
        [ Html.text (Result.withDefault "?" (Json.Decode.decodeString Json.Decode.string "\\"λ\\"")) ]
"""
# the paths that make a package one to refuse; the first is a link that leaves the package
HOSTILE = [("README.md", b"../../../../outside.txt"), ("src/../../../../../outside.elm", b"x"), ("src/C:/outside.elm", b"x"), ("src/..\\..\\outside.elm", b"x"), ("src/A.elm:outside.elm", b"x"), ("src/NUL.elm", b"x")]


def captured(cmd, cwd, env, stdin=b""):
    """(exit code, stdout, stderr). Through files: a service that Wine starts for a program (TLS: one) keeps its pipes open for 10 s"""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err, tempfile.TemporaryFile() as in_:
        in_.write(stdin); in_.seek(0)
        rc = subprocess.run(CAP + cmd, cwd=cwd, env=env, stdin=in_, stdout=out, stderr=err, timeout=1000).returncode
        out.seek(0); err.seek(0)
        return rc, out.read().decode(errors="replace"), err.read().decode(errors="replace")


def packages(say, run, dos, certs, work, short):
    cache = os.path.join(e1smoke.HOME_SRC, "packages")
    want = [("elm/core", "1.0.5"), ("elm/html", "1.0.1"), ("elm/json", "1.1.3"), ("elm/virtual-dom", "1.0.6")]
    site = winnet.Site(cache, want)
    proxy = winnet.Server(certs.context("good"), site=site)
    trust = os.path.join(work, "trust"); shutil.rmtree(trust, ignore_errors=True); os.makedirs(trust); shutil.copy(os.path.join(certs.d, "ca.pem"), trust)

    def home(k, name): d = os.path.join(work, name + "-" + k); shutil.rmtree(d, ignore_errors=True); return d
    def project(k, name, direct, indirect):
        d = home(k, "project " + name); os.makedirs(os.path.join(d, "src")); open(os.path.join(d, "src", "Page.elm"), "w").write(PAGE)
        json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": direct, "indirect": indirect},
                   "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
        return d
    def files(h):
        """what came from the site and what was made of it, without the compiled artifacts; the registry too"""
        top = os.path.join(h, "0.19.3", "packages"); all_ = {}
        for where, dirs, names in os.walk(top):
            all_[os.path.relpath(where, top)] = None
            for f in names:
                if not f.startswith("artifacts") and f != "lock": all_[os.path.relpath(os.path.join(where, f), top)] = open(os.path.join(where, f), "rb").read()
        return all_
    ways = {"https_proxy": "http://127.0.0.1:%d" % proxy.port, "SYSTEM_CERTIFICATE_PATH": trust}        # the second: Haskell's tls
    direct, indirect = {"elm/core": "1.0.5", "elm/html": "1.0.1", "elm/json": "1.1.3"}, {"elm/virtual-dom": "1.0.6"}
    homes = {k: home(k, "empty") for k in ("win", "ref")}; dirs = {k: project(k, "page", direct, indirect) for k in homes}
    for out in ("page.js", "page.html"):
        got = {k: run(k, ["make", "src/Page.elm", "--output=" + out], dirs[k], homes[k], ways) for k in homes}
        made = [os.path.join(d, out) for d in dirs.values()]
        say(all(g[0] == 0 for g in got.values()) and all(map(os.path.exists, made)) and filecmp.cmp(*made, shallow=False), "packages: an empty home is filled, %s equal" % out,
            "\n".join("%s exit %d\n%s%s" % (k, *g) for k, g in got.items()) + "\n" + "\n".join(proxy.seen[-30:]))
    have = {k: files(h) for k, h in homes.items()}
    odd = sorted(f for f in set(have["win"]) | set(have["ref"]) if have["win"].get(f, 0) != have["ref"].get(f, 0))
    say(not odd and len(have["ref"]) > 40, "packages: the %d files and folders of the packages equal" % len(have["ref"]), "\n".join(odd[:30]))

    # the proxy now shows a certificate of nobody: the same report, with the words of t5_http.c in it, and nothing asked after it
    for cert in ("wrong",) if short else ("self", "wrong"):
        bad = winnet.Server(certs.context(cert), site=site)
        h = home("win", "bad " + cert); d = project("win", "bad " + cert, direct, indirect)
        rc, _, err = run("win", ["make", "src/Page.elm", "--output=x.js"], d, h, {"https_proxy": "http://127.0.0.1:%d" % bad.port})
        say(rc != 0 and " SSL " in err.replace("\n", " ") and bad.seen and all(x.startswith("CONNECT") for x in bad.seen) and not os.path.exists(os.path.join(d, "x.js")),
            "packages: a certificate that is not good (%s) is refused" % cert, err[-1500:] + "\n" + "\n".join(bad.seen))

    # elm/html with one hostile path in its archive, by a site that gives the right hash for it
    zipped = os.path.join(cache, "elm", "html", "1.0.1"); elm_json = open(os.path.join(zipped, "elm.json"), "rb").read()
    for path, data in HOSTILE[3:4] if short else HOSTILE:          # the names alone are all in `winnet names`
        site.add("elm/html", "1.0.1", winnet.archive("html-1.0.1/", [("elm.json", elm_json), ("src/Html.elm", b"module Html exposing (..)\n"), (path, data)], links=["README.md"]), elm_json)
        h = home("win", "hostile"); d = project("win", "hostile", direct, indirect)
        rc, _, err = run("win", ["make", "src/Page.elm", "--output=x.js"], d, h, ways)
        there = [os.path.join(w, f) for w, _, fs in os.walk(h) for f in fs if "outside" in f or "NUL" in f or f == "Html.elm"]
        say(rc != 0 and "must not write" in " ".join(err.split()) and not there, "packages: an archive with %s%s is refused" % (path, " as a link out of it" if path == "README.md" else ""), err[-1500:] + "\n" + "\n".join(there))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--work")
    ap.add_argument("--mingw", default=os.path.join(os.path.dirname(ROOT), "tools", "llvm-mingw-20261202", "bin", "x86_64-w64-mingw32-clang"))
    ap.add_argument("--only", default="layer,version,make,errors,net,packages,commands,gitpkg,gui,native,repl,reactor"); ap.add_argument("--short", action="store_true"); ap.add_argument("--zlib"); ap.add_argument("--native"); ap.add_argument("--real", default="", help="the host's files for Windows (gui-host-w4/dist): part gui makes apps with them")
    ap.add_argument("--winhost", default=os.path.join(os.path.dirname(ROOT), "tools", "win-host", "llvm-mingw-20261202-ucrt-x86_64"), help="an llvm-mingw that runs on Windows; none: ''")
    a = ap.parse_args()
    work = os.path.abspath(a.work or tempfile.mkdtemp(prefix="winsmoke.")); os.makedirs(work, exist_ok=True)
    only = a.only.split(",")
    count = bad = 0; since = time.time()

    def say(ok, text, detail=""):
        nonlocal count, bad, since
        count += 1; bad += not ok; now = time.time(); took, since = now - since, now
        print(("ok   " if ok else "FAIL ") + text + (" (%.0f s)" % took if took >= 1 else "") + ("" if ok or not detail else "\n" + detail[-3000:]), flush=True)

    def dos(path): return "Z:" + path.replace("/", "\\")

    wenv = dict(os.environ, WINEPREFIX=os.path.join(work, "wine"), WINEDEBUG="-all", WINEDLLOVERRIDES="mscoree,mshtml=")
    for k in list(wenv):
        if k in ("FIRMIANA_HOME", "ELM_HOME", "FIRMIANA_SELFHOST") or k.lower() in PROXIES: wenv.pop(k); os.environ.pop(k, None)

    # Wine's own programs start once, here, and stay until the end: they would hold the pipes of the first program for 5 s, each time
    quiet = {"stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL, "env": wenv}
    subprocess.run(CAP + ["wineserver", "-k"], **quiet)
    subprocess.Popen([c if c != "900" else "3600" for c in CAP] + ["wineserver", "-f", "-p"], **quiet)
    subprocess.run(CAP + ["wineboot", "-i"], **quiet)

    def run(which, args, cwd, home, more={}):
        """(exit code, stdout, stderr)"""
        env, cmd = (dict(wenv, ELM_HOME=dos(home)), ["wine", os.path.abspath(a.exe)]) if which == "win" else (e1smoke.env_for(home), [os.path.abspath(a.ref)])
        return captured(cmd + args, cwd, dict(env, **more))

    def fresh(name):
        return {k: e1smoke.fresh_home(os.path.join(work, name + "-" + k)) for k in ("win", "ref")}

    if "layer" in only:
        d = os.path.join(work, "layer"); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
        kernel = os.path.join(e1build.TOOL, "kernel")
        p = subprocess.run([a.mingw, "-O1", "-w", "-I" + os.path.join(ROOT, "runtime"), "-I" + kernel, os.path.join(HERE, "wintest.c"), os.path.join(kernel, "t5_win_fs.c"),
                            os.path.join(kernel, "t5_win_proc.c"), "-o", "wintest.exe", "-static", "-lshell32", "-lole32", "-luuid"], cwd=d, capture_output=True, text=True)
        if p.returncode == 0: p = subprocess.run(CAP + ["wine", "wintest.exe"], cwd=d, env=wenv, capture_output=True, text=True, timeout=1000)
        say(p.returncode == 0 and " 0 failed" in p.stdout, "the layer alone (wintest.c)", p.stdout + p.stderr)

    homes = fresh("home")
    if "version" in only:
        for args in (["version"], ["--version"]):
            got = {k: run(k, args, work, homes[k]) for k in homes}
            say(got["win"] == got["ref"], "fmn %s: %s" % (args[0], got["win"][1].split("\n")[0]), repr(got))

    tests = {t["name"]: os.path.normpath(os.path.join(ROOT, "firmiana-tests", "runall", t["fmn"])) for t in json.load(open(os.path.join(ROOT, "firmiana-tests", "runall", "suite.json")))["tests"]}

    def project(where, name):
        d = os.path.join(where, name)
        if name == "hello":
            shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src"))
            open(os.path.join(d, "src", "Hello.elm"), "w").write(HELLO)
            json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
                       "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
            return d, "src/Hello.elm"
        src = tests[name]; root = os.path.dirname(src)
        while not os.path.exists(os.path.join(root, "elm.json")): root = os.path.dirname(root)
        return e1smoke.copy_project(root, d), os.path.relpath(src, root)

    if "make" in only:
        odd = "naïve λ folder"
        for where, rounds in (("plain", ["cold"] if a.short else ["cold", "warm"]), (odd, ["in a path with a space and letters, packages in a long one"])):
            if where != "plain": homes = {k: e1smoke.fresh_home(os.path.join(work, "odd home é-" + k, *(["long " + "x" * 90] * 3))) for k in homes}
            for name in (["hello"] if where == "plain" else PROGRAMS[-1:]) if a.short else ["hello"] + PROGRAMS:
                dirs = {k: project(os.path.join(work, "make-" + k, where), name) for k in homes}
                for r in rounds:
                    for out in ("main.js", "main.c"):
                        got = {k: run(k, ["make", main, "--output=" + out], d, homes[k]) for k, (d, main) in dirs.items()}
                        files = [os.path.join(d, out) for d, _ in dirs.values()]
                        same = all(g[0] == 0 for g in got.values()) and all(map(os.path.exists, files)) and filecmp.cmp(*files, shallow=False)
                        say(same, "%s %s, %s: equal" % (name, out, r), "\n".join("%s exit %d\n%s%s" % (k, *g) for k, g in got.items()))
                        for f in files:
                            if os.path.exists(f): os.remove(f)

    if "errors" in only:
        def plain(text, d):
            """Windows writes \\ in paths, and only there: the programs have none. In JSON it is doubled"""
            text = re.sub('"path":"[^"]*"', lambda m: m.group(0).replace("\\\\", "\\"), text)
            return re.sub("-{2,}", "--", text.replace(dos(d), "DIR").replace(d, "DIR").replace("\\", "/"))
        if a.short: ERRORS.pop("Syntax"); ERRORS.pop("Wrong"); ERRORS.pop("Name")
        dirs = {}
        for k in homes:
            d = dirs[k] = os.path.join(work, "errors-" + k); shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src", "Sub"))
            for f, s in list(ERROR_FILES.items()) + [(m + ".elm", s) for m, (_, s) in ERRORS.items()]: open(os.path.join(d, "src", f), "w").write(s)
            json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5", "elm/html": "1.0.1"},
                       "indirect": {"elm/json": "1.1.3", "elm/virtual-dom": "1.0.6"}}, "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
        for name, title, args in [(m, t, ["src/%s.elm" % m, "--output=/dev/null"]) for m, (t, _) in ERRORS.items()] + [("a missing file", "FILE NOT FOUND", ["src/None.elm", "--output=x.js"]), ("json report", "TYPE MISMATCH", ["src/Type.elm", "--report=json", "--output=/dev/null"])]:
            got = {k: run(k, ["make"] + args, dirs[k], homes[k]) for k in homes}
            texts = {k: plain(g[2], dirs[k]) for k, g in got.items()}
            say(got["win"][0] == got["ref"][0] != 0 and texts["win"] == texts["ref"] and title in texts["ref"], "error %s: exit code and report equal" % name,
                "\n".join("%s exit %d\n%s" % (k, got[k][0], texts[k][:1400]) for k in got))

    if "net" in only or "packages" in only or "commands" in only:
        certs = winnet.Certs(os.path.join(work, "certs"))
        zlib = winbuild.zlib_sources(work) if not a.zlib else os.path.abspath(a.zlib)
        zfiles = [f for f in sorted(glob.glob(os.path.join(zlib, "*.c"))) if not os.path.basename(f).startswith("gz")]
        prog = {"win": winnet.build(work, a.mingw, e1build.TOOL, ROOT, ["-I" + zlib] + zfiles + ["-static"] + winbuild.LIBS + ["-lcrypt32"], "winnet.exe"),
                "ref": winnet.build(work, "gcc", e1build.TOOL, ROOT, ["-lcurl", "-lz"], "winnet")}
        def net(which, args, more):
            return captured((["wine"] if which == "win" else []) + [prog[which]] + args, work, dict(wenv, **more))[1].replace("\r\n", "\n")
        got = net("win", ["names"], {}); say(" 0 wrong" in got, "the paths of an archive that are refused", got)
        got = net("win", ["addroot", "certs/ca.der"], {}); say(got == "added\n", "our root is trusted in this Wine", got)
        if "net" in only: winnet.transport(say, net, certs, a.short)
    if "packages" in only:
        packages(say, run, dos, certs, work, a.short)
    if "commands" in only:
        def command(k, args, cwd, home, port, stdin=b""):
            env, cmd = (dict(wenv, ELM_HOME=dos(home)), ["wine", os.path.abspath(a.exe)]) if k == "win" else (dict(e1smoke.env_for(home), SYSTEM_CERTIFICATE_PATH=certs.d + "/root"), [os.path.abspath(a.ref)])
            return captured(cmd + args, cwd, dict(env, https_proxy="http://127.0.0.1:%d" % port), stdin)
        os.makedirs(certs.d + "/root", exist_ok=True); shutil.copy(certs.d + "/ca.pem", certs.d + "/root")
        # reports are filled to 80 columns, and the paths in them are longer by "Z:": the words are compared, with / in paths
        pkgcmds.use_programs(a.exe, a.ref)
        pkgcmds.packages(say, command, ("win", "ref"), os.path.join(work, "commands"), certs, ("install", "diff", "bump"), a.short, lambda k, text: re.sub("-{2,}", "--", " ".join(text.replace("Z:\\", "\\").replace("\\", "/").split())))
        for args, code, has in ((["gui", "--help"], 0, "fmn gui pack PAGE.html"), (["gui", "run", "p.html"], 1, "NO GUI HOST")):
            got = run("win", args, work, homes["win"]); say(got[0] == code and has in got[1] + got[2], "fmn %s: exit %d" % (" ".join(args), code), repr(got))

    if "gitpkg" in only:   # REG-R1
        gitpkgcmds.wine(say, captured, dos, wenv, os.path.abspath(a.exe), os.path.abspath(a.ref), a.mingw, work, a.short)

    if "gui" in only:      # WIN-D4c
        wingui.gui(say, captured, dos, wenv, os.path.abspath(a.exe), os.path.abspath(a.ref), a.mingw, work, e1smoke.fresh_home, a.winhost if a.winhost and os.path.isdir(a.winhost) else None, a.short,
                   os.path.abspath(a.real) if a.real else None)

    if "native" in only:
        winnative.native(say, captured, dos, wenv, os.path.abspath(a.exe), os.path.abspath(a.ref), a.mingw, e1smoke.fresh_home, work, a.short, a.winhost if a.winhost and os.path.isdir(a.winhost) else None, a.native and a.native.split(","))

    if "repl" in only:       # WIN-D4b-4
        winrepl.repl(say, captured, dos, wenv, os.path.abspath(a.exe), os.path.abspath(a.ref), a.mingw, e1smoke.fresh_home, work, a.short)
    if "reactor" in only:
        winreactor.reactor(say, captured, dos, wenv, os.path.abspath(a.exe), os.path.abspath(a.ref), a.mingw, work, a.short)

    subprocess.run(["wineserver", "-k"], env=wenv, capture_output=True)
    print("winsmoke: %d checks, %d failed" % (count, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
