#!/usr/bin/env python3
"""publishcmds.py --compiler FIRMIANA [--old EXE] [--work DIR]
PUB-0: the parts of `fmn publish` (the Haskell compiler) that need no upload. A Firmiana package is refused and nothing is sent; an Elm
package goes on to the site; git's output does not hang it.

Nothing leaves this computer: every run gets winnet.py's proxy, which answers for package.elm-lang.org and github.com (not for
api.github.com: that is where an Elm package stops here) and records what was asked. --old: a compiler from before, for the hang
(printed, not counted)."""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1smoke
import pkgcmds
import winnet

README = "# pure\n\n" + "A package made by publishcmds.py, to see how far `publish` goes with it. " * 6
MODULE = """module %(name)s exposing (one)

{-| A module.

@docs one

-}
%(imports)s

{-| One. -}
one : Int
one =
    1
"""


def module(name="Pure", imports=""):
    return MODULE % dict(name=name, imports=imports)


def project(d, files=(), manifest="elm.json", app=False, deps=(), **more):
    shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src"))
    j = dict(pkgcmds.APP) if app else pkgcmds.package_json("test/pure", "1.0.0", ["Pure"], dict({"elm/core": "1.0.0 <= v < 2.0.0"}, **{k: "1.0.0 <= v < 2.0.0" for k in deps}))
    j.update(more)
    all_files = dict({"src/Pure.elm": module(), "README.md": README, "LICENSE": "BSD\n", ".gitignore": "elm-stuff/\n"}, **dict(files))
    all_files[manifest] = json.dumps(j, indent=4)
    for name, text in all_files.items():
        if text is None: continue
        os.makedirs(os.path.dirname(os.path.join(d, name)), exist_ok=True); open(os.path.join(d, name), "w").write(text)


def tag(d):
    git = ["git", "-c", "user.name=test", "-c", "user.email=test@invalid", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
    for args in (["init", "-q"], ["add", "-A"], ["commit", "-q", "-m", "one"], ["tag", "1.0.0"]): subprocess.run(git + args, cwd=d, check=True, capture_output=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--old"); ap.add_argument("--work")
    a = ap.parse_args()
    work = os.path.abspath(a.work or tempfile.mkdtemp(prefix="publishcmds.")); os.makedirs(work, exist_ok=True)
    exe = os.path.abspath(a.compiler)
    count = bad = 0

    def say(ok, text, detail=""):
        nonlocal count, bad
        count += 1; bad += not ok
        print(("ok   " if ok else "FAIL ") + text + ("" if ok or not detail else "\n" + detail[-3000:]), flush=True)

    for k in list(os.environ):
        if k.lower() in ("http_proxy", "https_proxy", "all_proxy", "no_proxy"): del os.environ[k]
    certs = winnet.Certs(os.path.join(work, "certs"))
    trust = os.path.join(work, "trust"); shutil.rmtree(trust, ignore_errors=True); os.makedirs(trust); shutil.copy(os.path.join(certs.d, "ca.pem"), trust)
    home = e1smoke.fresh_home(os.path.join(work, "home"))
    site = winnet.Site(os.path.join(home, "0.19.3", "packages"), [])
    server = winnet.Server(certs.context("good"), site=site)
    proxy = "http://127.0.0.1:%d" % server.port

    def publish(d, compiler=exe, limit=300):
        server.seen.clear()
        env = dict(e1smoke.env_for(home), https_proxy=proxy, http_proxy=proxy, SYSTEM_CERTIFICATE_PATH=trust)
        p = subprocess.run(pkgcmds.CAP[:-1] + [str(limit), compiler, "publish"], cwd=d, env=env, stdin=subprocess.DEVNULL, capture_output=True)
        return p.returncode, (p.stdout + p.stderr).decode(errors="replace"), list(server.seen)

    d = os.path.join(work, "p")

    def refused(name, file, what, **kw):
        project(d, **kw)
        code, out, seen = publish(d)
        text = " ".join(out.split())
        say(code == 1 and "FIRMIANA PACKAGE" in out and file in out and what in text and "Firmiana packages cannot go to Elm's package site" in text,
            "refused, %s: exit 1, names %s" % (name, file), "exit %d\n%s" % (code, out))
        say(not seen, "refused, %s: nothing was sent" % name, repr(seen))

    refused("a .fmn module", "src/Extra/Fast.fmn", "has a .fmn module", files={"src/Extra/Fast.fmn": module("Extra.Fast")})
    refused("a \"firmiana\" object", "elm.json", "has a \"firmiana\" object in elm.json", firmiana={})
    refused("firmiana.json beside elm.json", "firmiana.json", "has a firmiana.json", files={"firmiana.json": "{}"})
    refused("firmiana.json alone", "firmiana.json", "has a firmiana.json", manifest="firmiana.json")
    for m in ("Vector", "Cli", "Console", "Int8", "Word64", "Concurrent", "Iter", "Utf8", "Firmiana.Host"):
        refused("import " + m, "src/Pure.elm", "imports %s, a module that only Firmiana has" % m, files={"src/Pure.elm": module(imports="\nimport %s\n" % m)})
    refused("an import in a module that is not exposed", "src/Inner.elm", "imports Vector", files={"src/Inner.elm": module("Inner", "\nimport Vector as V\n")})
    refused("an extern declaration", "src/Pure.elm", "has an `extern` declaration", files={"src/Pure.elm": module() + "\n\nextern \"cbrt\" cbrt : Float -> Float\n"})

    def passes(name, say_too="", **kw):
        project(d, **kw)
        code, out, seen = publish(d)
        say("FIRMIANA PACKAGE" not in out and any("all-packages" in s for s in seen) and say_too in " ".join(out.split()), "not refused, %s" % name, "exit %d\n%s\n%s" % (code, out, seen))

    os.makedirs(os.path.join(home, "0.19.3", "packages", "test", "dep", "1.0.0"))
    json.dump(pkgcmds.package_json("test/dep", "1.0.0", ["Clock"], {}), open(os.path.join(home, "0.19.3", "packages", "test", "dep", "1.0.0", "elm.json"), "w"))
    passes("an own module named Vector", files={"src/Pure.elm": module(imports="\nimport Vector\n"), "src/Vector.elm": module("Vector")}, say_too="Verified documentation")
    passes("a dependency's module named Clock", deps=["test/dep"], files={"src/Pure.elm": module(imports="\nimport Clock\n")})
    passes("`extern` as a name", files={"src/Pure.elm": module() + "\n\nextern : Int\nextern =\n    1\n"}, say_too="Verified documentation")
    passes("an application with a .fmn module", app=True, files={"src/Main.fmn": module("Main")}, say_too="UNPUBLISHABLE")

    # an Elm package: past the guard, through the checks and git, to GitHub's answer (the proxy has none)
    def elm_package(extra=()):
        project(d, files=extra); tag(d)
    elm_package()
    code, out, seen = publish(d)
    say(code == 1 and "FIRMIANA PACKAGE" not in out and "Verified documentation" in out and "CONNECT api.github.com:443" in seen,
        "an Elm package: checked, and GitHub asked for the tag", "exit %d\n%s\n%s" % (code, out, seen))

    # the tagged commit names over 70 KB of files
    many = {"notes/%04d-%s.txt" % (i, "a-long-file-name-" * 3): "" for i in range(1400)}
    print("     the commit names %d bytes of files" % sum(len(n) + 1 for n in many))
    elm_package(many)
    code, out, seen = publish(d, limit=60)
    say(code == 1 and "CONNECT api.github.com:443" in seen, "a commit of many files: no hang (limit 60 s)", "exit %d\n%s\n%s" % (code, out, seen))
    if a.old:
        code, out, seen = publish(d, os.path.abspath(a.old), limit=60)
        print("     before (%s): exit %d%s" % (os.path.basename(a.old), code, ", stopped by the 60 s limit: it hangs" if code == 124 else ""))

    print("publishcmds: %d checks, %d failed" % (count, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
