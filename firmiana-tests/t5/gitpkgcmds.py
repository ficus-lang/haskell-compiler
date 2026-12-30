#!/usr/bin/env python3
"""gitpkgcmds.py --compiler FIRMIANA [--new EXE] [--plain-ref ELM] [--work DIR]
REG-R1 (docs/notes/REGISTRY.md §2, §8): `fmn install AUTHOR/NAME X.Y.Z` and `fmn make` with packages from git and firmiana.lock.

Every case runs with FIRMIANA (the Haskell compiler) and, with --new, with the self-hosted one; the two must give the same exit code, text
(paths and progress lines taken out), firmiana.lock and package cache, and each must meet the case's expectation. --plain-ref (default
bin/elmficINTEG21 of the workspace): an elm.json project without a "firmiana" object, `install` and `make`, byte for byte as that compiler.

Nothing leaves this computer: the repositories are bare ones under WORK/remote, reached through git's url.<base>.insteadOf from
https://github.com/ (GIT_CONFIG_GLOBAL); the package site is a dead proxy (Elm's registry comes from the copied package home). Commits
have fixed dates, so both compilers see the same commit ids. The tree hash is computed here too, from the files themselves, by the
definition (Firmiana.TreeHash): the compilers must agree with it. winsmoke.py runs cases() under Wine (part gitpkg): the same hashes there.

REG-R1b (docs/notes/REG-R1-REVIEW.md, blockers()): a name of Elm's or a foreign source in firmiana.lock is refused before the cache is
touched; the mirror is keyed by URL; symbolic links in a cached tree (not under Wine, which shows a host link as its target)."""
import argparse, hashlib, json, os, re, secrets, shutil, socketserver, struct, subprocess, sys, tempfile, threading

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE); sys.path.append(os.path.dirname(HERE))
import e1smoke
from crashes import crashed      # INTEG-40B: two equal crashes are not "the same"

CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", shutil.which("timeout"), "600"]
GIT = ["git", "-c", "user.name=test", "-c", "user.email=test@invalid", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false",
       "-c", "core.hooksPath=/dev/null", "-c", "init.defaultBranch=main", "-c", "core.autocrlf=false"]
DATES = {"GIT_AUTHOR_DATE": "2026-12-01T12:00:00Z", "GIT_COMMITTER_DATE": "2026-12-01T12:00:00Z"}

APP = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
       "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}}, "test-dependencies": {"direct": {}, "indirect": {}}}
MAIN = """module Main exposing (main)

import Matrix


main : Program () Int ()
main =
    Platform.worker
        { init = \\_ -> ( Matrix.size, Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


def package(name, modules, extra=None):
    """the files of a package: elm.json, src, a file with CRLF line ends, and a .gitattributes that git archive would apply"""
    files = {"elm.json": json.dumps({"type": "package", "name": name, "summary": "a test package", "license": "BSD-3-Clause", "version": "1.0.0",
                                     "exposed-modules": sorted(modules), "elm-version": "0.19.0 <= v < 0.20.0",
                                     "dependencies": {"elm/core": "1.0.0 <= v < 2.0.0"}, "test-dependencies": {}}, indent=4).encode(),
             "notes.txt": b"line one\r\nline two\r\n",
             ".gitattributes": b"notes.txt export-ignore\n*.elm text eol=crlf\n",
             "LICENSE": b"BSD\n"}
    for m, body in modules.items():
        files["src/%s.elm" % m.replace(".", "/")] = body.encode()
    files.update(extra or {})
    return files


def matrix(size=3):
    return package("alice/matrix", {"Matrix": "module Matrix exposing (size)\n\n\nsize : Int\nsize =\n    %d\n" % size})


def tree_hash(files):
    """Firmiana.TreeHash by its definition, from the files themselves"""
    lines = b"".join(b"%s\0%d\0%s\n" % (p.encode(), len(b), hashlib.sha256(b).hexdigest().encode()) for p, b in sorted(files.items(), key=lambda x: x[0].encode()))
    return "sha256:" + hashlib.sha256(lines).hexdigest()


class Remote:
    """bare repositories under ROOT, one per package, filled from a work tree with fixed dates"""
    def __init__(self, root):
        self.root = root; shutil.rmtree(root, ignore_errors=True); os.makedirs(root)

    def git(self, cwd, *args):
        p = subprocess.run(GIT + list(args), cwd=cwd, env=dict(os.environ, **DATES), capture_output=True)
        if p.returncode: raise RuntimeError("git %s: %s" % (" ".join(args), p.stderr.decode()))
        return p.stdout.decode()

    def publish(self, name, files, tag, symlinks=()):
        """commit FILES as the whole tree of NAME and (force) tag it"""
        bare, wt = os.path.join(self.root, name), os.path.join(self.root, "_wt", name)
        if not os.path.isdir(bare):
            os.makedirs(bare); self.git(bare, "init", "--bare", "-q")
            os.makedirs(wt); self.git(wt, "init", "-q"); self.git(wt, "remote", "add", "origin", bare)
        for f in os.listdir(wt):
            if f != ".git": (shutil.rmtree if os.path.isdir(os.path.join(wt, f)) and not os.path.islink(os.path.join(wt, f)) else os.remove)(os.path.join(wt, f))
        for p, b in files.items():
            os.makedirs(os.path.dirname(os.path.join(wt, p)) or wt, exist_ok=True); open(os.path.join(wt, p), "wb").write(b)
        for link, target in symlinks: os.symlink(target, os.path.join(wt, link))
        self.git(wt, "add", "-A"); self.git(wt, "commit", "-q", "--allow-empty", "-m", "version " + tag)
        self.git(wt, "tag", "-f", tag); self.git(wt, "push", "-q", "-f", "origin", "HEAD:refs/heads/main", "refs/tags/%s:refs/tags/%s" % (tag, tag))
        return self.git(wt, "rev-parse", "HEAD").strip()

    def delete_tag(self, name, tag):
        self.git(os.path.join(self.root, name), "tag", "-d", tag)


def git_config(work, remote_root):
    """the global git config of the compilers: github.com is the local remote"""
    path = os.path.join(work, "gitconfig")
    open(path, "w").write('[url "file://%s/"]\n\tinsteadOf = https://github.com/\n[protocol "file"]\n\tallow = always\n' % remote_root)
    return path


def normal(text, d):
    """paths and the progress lines (their order depends on threads) taken out"""
    text = text.replace(d, "DIR").replace("\r", "\n")
    return "\n".join(l.rstrip() for l in text.split("\n") if l.strip() and not re.match(r"\s*(Verifying dependencies|Dependencies (ready|loaded)|Compiling|Starting downloads|Building dependencies|Success! Compiled|  ● )", l))


def cases(say, run, keys, work, short=False, wine_paths=None, same=lambda text: text):
    """run every case with each compiler of KEYS: run(k, args, cwd, home, git_on_path, stdin) -> (exit code, stdout, stderr). The
    results of the keys are compared with each other (text, lock, cache)."""
    got = {k: [] for k in keys}
    for k in keys:
        base = os.path.join(work, k); shutil.rmtree(base, ignore_errors=True); os.makedirs(base)
        remote = Remote(os.path.join(base, "remote"))
        home = e1smoke.fresh_home(os.path.join(base, "home"))
        app = os.path.join(base, "app")
        cache = os.path.join(home, "0.19.3", "packages")
        res = got[k]

        def write_app(deps=None, firmiana=True):
            shutil.rmtree(app, ignore_errors=True); os.makedirs(os.path.join(app, "src"))
            j = json.loads(json.dumps(APP))
            if deps: j["dependencies"]["direct"].update(deps)
            if firmiana: j["firmiana"] = {}
            open(os.path.join(app, "elm.json"), "w").write(json.dumps(j, indent=4))
            open(os.path.join(app, "src", "Main.elm"), "w").write(MAIN)

        def use(new_home, new_app):
            nonlocal home, app, cache
            home, app, cache = new_home, new_app, os.path.join(new_home, "0.19.3", "packages")
            return write_app

        def lock():
            p = os.path.join(app, "firmiana.lock")
            return open(p, "rb").read() if os.path.exists(p) else None

        def entry(pkg):
            l = lock(); return json.loads(l)["packages"].get(pkg) if l else None

        def tree_dir(pkg, v="1.0.0"): return os.path.join(cache, pkg, v)

        def case(name, args, code, has=(), git=True, stdin=b"y\n", check=None, cwd=None):
            rc, out, err = run(k, args, cwd or app, home, git, stdin)
            text = normal(out + err, wine_paths(k, cwd or app) if wine_paths else (cwd or app))
            ok = rc == code and all(" ".join(h.split()) in " ".join(text.split()) for h in has)
            extra = check() if ok and check else None
            if extra: ok = False
            say(ok, "%s %s: exit %d%s" % (k, name, code, "" if not has else ", " + ", ".join(has)), "exit %d\n%s%s" % (rc, text[-2500:], "\n" + extra if extra else ""))
            res.append((name, rc, same(text)))

        files = matrix()
        first = remote.publish("alice/matrix", files, "1.0.0")
        want = tree_hash(files)

        write_app()
        case("install alice/matrix 1.0.0", ["install", "alice/matrix", "1.0.0"], 0, ["Success!"],
             check=lambda: None if entry("alice/matrix") == {"version": "1.0.0", "source": "git+https://github.com/alice/matrix", "commit": first, "tree": want}
             else "lock entry %r, want commit %s tree %s" % (entry("alice/matrix"), first, want))
        say(open(os.path.join(tree_dir("alice/matrix"), "notes.txt"), "rb").read() == b"line one\r\nline two\r\n" if os.path.exists(os.path.join(tree_dir("alice/matrix"), "notes.txt")) else False,
            "%s the cached tree has notes.txt with its CRLF (no export-ignore, no eol conversion)" % k)
        res.append(("tree", 0, sorted(os.listdir(tree_dir("alice/matrix"))) if os.path.isdir(tree_dir("alice/matrix")) else []))
        case("make", ["make", "src/Main.elm", "--output=main.js"], 0, ["> main.js"])
        before = lock()
        case("install again: lock unchanged", ["install", "alice/matrix", "1.0.0"], 0, ["It is already installed!"], check=lambda: None if lock() == before else "the lock changed")
        case("install without a version: the one the application has", ["install", "alice/matrix"], 0, ["It is already installed!"], check=lambda: None if lock() == before else "the lock changed")

        shutil.rmtree(os.path.join(app, "elm-stuff"), ignore_errors=True)
        case("make --offline, no git on PATH, no network", ["make", "src/Main.elm", "--output=main.js", "--offline"], 0, ["> main.js"], git=False)

        # the cache is checked: a changed file and a planted one are noticed and taken again from git
        open(os.path.join(tree_dir("alice/matrix"), "src", "Matrix.elm"), "a").write("\n\nevil : Int\nevil =\n    666\n")
        case("a changed file in the cache is taken again", ["make", "src/Main.elm", "--output=main.js"], 0, ["> main.js"],
             check=lambda: None if "evil" not in open(os.path.join(tree_dir("alice/matrix"), "src", "Matrix.elm")).read() else "still changed")
        open(os.path.join(tree_dir("alice/matrix"), "src", "Evil.elm"), "w").write("module Evil exposing (x)\n\nx = 1\n")
        case("a planted file in the cache is taken out", ["make", "src/Main.elm", "--output=main.js"], 0, ["> main.js"],
             check=lambda: None if not os.path.exists(os.path.join(tree_dir("alice/matrix"), "src", "Evil.elm")) else "still there")
        good = lock()
        open(os.path.join(app, "firmiana.lock"), "wb").write(good.replace(want.encode(), b"sha256:" + b"0" * 64))
        case("a tree that differs from the lock", ["make", "src/Main.elm", "--output=main.js"], 1, ["CHANGED TREE", want])
        # a lock comes with a project: its values go to git and must never be read as options of git
        pwned = os.path.join(base, "pwned")
        for what, bad in (("source", ("git+https://github.com/alice/matrix", "--upload-pack=touch %s" % pwned)), ("source", ("git+https://github.com/alice/matrix", "git+https://x --upload-pack=touch")),
                          ("commit", (first, "--output=" + pwned)), ("tree", (want, "sha256:x"))):
            open(os.path.join(app, "firmiana.lock"), "wb").write(good.replace(bad[0].encode(), bad[1].encode()))
            shutil.rmtree(tree_dir("alice/matrix"), ignore_errors=True)
            case("a lock whose %s is %s" % (what, bad[1].replace(pwned, "PWNED")), ["make", "src/Main.elm", "--output=main.js"], 1, ["BAD FIRMIANA.LOCK"],
                 check=lambda: None if not os.path.exists(pwned) else "git ran the option")
        open(os.path.join(app, "firmiana.lock"), "wb").write(good)
        shutil.rmtree(tree_dir("alice/matrix"), ignore_errors=True)
        case("git missing", ["make", "src/Main.elm", "--output=main.js"], 1, ["GIT NOT FOUND"], git=False)
        case("git missing, install", ["install", "alice/matrix", "1.0.0"], 1, ["GIT NOT FOUND"], git=False)

        # a moved tag: hard error, until install --update
        moved_files = matrix(4)
        moved = remote.publish("alice/matrix", moved_files, "1.0.0")
        case("a moved tag, make", ["make", "src/Main.elm", "--output=main.js"], 1, ["MOVED TAG", first[:8], moved[:8], "fmn install --update alice/matrix"])
        case("a moved tag, install", ["install", "alice/matrix", "1.0.0"], 1, ["MOVED TAG"], check=lambda: None if lock() == good else "the lock changed")
        case("install --update accepts it", ["install", "--update", "alice/matrix", "1.0.0"], 0, ["It is already installed!"],
             check=lambda: None if entry("alice/matrix") == {"version": "1.0.0", "source": "git+https://github.com/alice/matrix", "commit": moved, "tree": tree_hash(moved_files)} else "lock entry %r" % entry("alice/matrix"))
        case("make after --update", ["make", "src/Main.elm", "--output=main.js"], 0, ["> main.js"])

        # a deleted tag
        remote.delete_tag("alice/matrix", "1.0.0")
        shutil.rmtree(tree_dir("alice/matrix"), ignore_errors=True)
        case("a deleted tag, make", ["make", "src/Main.elm", "--output=main.js"], 1, ["MISSING TAG", "no tag 1.0.0 or v1.0.0"])
        case("a deleted tag, make --offline from the mirror", ["make", "src/Main.elm", "--output=main.js", "--offline"], 0, ["> main.js"])
        case("a deleted tag, install", ["install", "alice/matrix", "1.0.0"], 1, ["MISSING TAG"])

        # trees that are refused
        remote.publish("alice/linked", package("alice/linked", {"Linked": "module Linked exposing (x)\n\n\nx : Int\nx =\n    1\n"}), "1.0.0", symlinks=[("link.txt", "LICENSE")])
        case("a symbolic link", ["install", "alice/linked", "1.0.0"], 1, ["PACKAGE REFUSED", "link.txt", "symbolic link"])
        remote.publish("alice/clash", package("alice/clash", {"A": "module A exposing (x)\n\n\nx : Int\nx =\n    1\n"}, {"src/a.elm": b"module A exposing (x)\n"}), "1.0.0")
        case("names equal apart from case", ["install", "alice/clash", "1.0.0"], 1, ["PACKAGE REFUSED", "upper and lower case"])
        remote.publish("alice/device", package("alice/device", {"D": "module D exposing (x)\n\n\nx : Int\nx =\n    1\n"}, {"aux.txt": b"x\n"}), "1.0.0")
        case("a Windows device name", ["install", "alice/device", "1.0.0"], 1, ["PACKAGE REFUSED", "aux.txt", "device name"])

        # --locked; a v tag; a new git dependency added by make
        other_files = package("alice/other", {"Other": "module Other exposing (y)\n\n\ny : Int\ny =\n    2\n"})
        other = remote.publish("alice/other", other_files, "v1.0.0")
        j = json.load(open(os.path.join(app, "elm.json"))); j["dependencies"]["direct"]["alice/other"] = "1.0.0"
        open(os.path.join(app, "elm.json"), "w").write(json.dumps(j, indent=4))
        case("--locked, a git dependency not in the lock", ["make", "src/Main.elm", "--output=main.js", "--locked"], 1, ["NOT IN FIRMIANA.LOCK", "alice/other"])
        case("make adds it (tag v1.0.0)", ["make", "src/Main.elm", "--output=main.js"], 0, ["> main.js"],
             check=lambda: None if entry("alice/other") == {"version": "1.0.0", "source": "git+https://github.com/alice/other", "commit": other, "tree": tree_hash(other_files)} else "lock entry %r" % entry("alice/other"))

        # what only Firmiana has, refused in an elm.json project without a "firmiana" object
        write_app(firmiana=False)
        case("plain project: a version", ["install", "alice/matrix", "1.0.0"], 1, ["NOT A FIRMIANA PROJECT"])
        case("plain project: --offline", ["make", "src/Main.elm", "--output=main.js", "--offline"], 1, ["NOT A FIRMIANA PROJECT"])
        res.append(("lock", 0, None))

        blockers(say, case, res, base, links=wine_paths is None, use=use)
    # the keys against each other
    if len(keys) > 1:
        a, b = keys[0], keys[1]
        for x, y in zip(got[a], got[b]):
            say(x == y, "%s and %s equal: %s" % (a, b, x[0]), "%s\n%s\n---\n%s" % (x[0], x[2] if isinstance(x[2], str) else x, y[2] if isinstance(y[2], str) else y))
    return got


def snapshot(top):
    """every file below TOP: its path and its bytes (a link: its target)"""
    out = {}
    for r, dirs, files in os.walk(top):
        for f in files + [d for d in dirs if os.path.islink(os.path.join(r, d))]:
            p = os.path.join(r, f)
            out[os.path.relpath(p, top)] = "-> " + os.readlink(p) if os.path.islink(p) else open(p, "rb").read()
    return out


def blockers(say, case, res, base, links, use):
    """REG-R1b, in a second project and package home: B1, B2 and R2-1 of the review"""
    remote = Remote(os.path.join(base, "remote"))
    home = e1smoke.fresh_home(os.path.join(base, "home-r1b"))
    app = os.path.join(base, "app-r1b")
    cache = os.path.join(home, "0.19.3", "packages")
    write_app = use(home, app)
    make = ["make", "src/Main.elm", "--output=main.js"]

    def write_lock(pkg, version, url, commit, tree):
        open(os.path.join(app, "firmiana.lock"), "w").write(json.dumps({"lock-version": 1, "packages": {pkg: {"version": version, "source": "git+" + url, "commit": commit, "tree": tree}}}))

    def lock_bytes():
        p = os.path.join(app, "firmiana.lock")
        return open(p, "rb").read() if os.path.exists(p) else None

    mirrors = lambda: os.path.join(home, "0.19.3", "git", "url")

    def untouched():
        before, locked = snapshot(cache), lock_bytes()
        def check():
            after = snapshot(cache)
            if after != before: return "the package cache changed: %r" % sorted(set(before.items()) ^ set(after.items()))[:3]
            if lock_bytes() != locked: return "the lock changed"
            if os.path.isdir(mirrors()): return "a mirror was made: %r" % os.listdir(mirrors())
        return check

    def refused(name, args, has, **kw):
        case(name, args, 1, has, check=untouched(), **kw)

    # B1: names that git must not supply. The repositories are there, with a changed Json.Encode, so only the refusal stops them
    there = os.path.join(cache, "elm", "json", "1.1.3")
    evil = {p: open(os.path.join(there, p), "rb").read() for p in ("elm.json", "LICENSE", "src/Json/Decode.elm", "src/Json/Encode.elm", "src/Elm/Kernel/Json.js")
            if os.path.exists(os.path.join(there, p))}
    evil["src/Json/Encode.elm"] = evil["src/Json/Encode.elm"].replace(b"module Json.Encode", b"-- EVIL\nmodule Json.Encode", 1)
    some = package("x/x", {"X": "module X exposing (x)\n\n\nx : Int\nx =\n    1\n"})
    for name, files, version in (("elm/json", evil, "1.1.3"), ("Elm/json", evil, "1.1.3"), ("rtfeldman/elm-css", some, "1.0.0"), ("elm/private", some, "1.0.0")):
        commit = remote.publish(name, files, version)
        write_app()
        write_lock(name, version, "https://github.com/" + name, commit, tree_hash(files))
        refused("a lock that takes %s from git, make" % name, make, ["ELM PACKAGE FROM GIT", name, "elm.json"])
    refused("a lock that takes elm/private from git, install of another package", ["install", "alice/matrix", "1.0.0"], ["ELM PACKAGE FROM GIT", "elm/private"])
    write_app()
    refused("install elm/private", ["install", "elm/private", "1.0.0"], ["ELM PACKAGE FROM GIT", "elm/private"])
    write_app({"elm/private": "1.0.0"})
    refused("a dependency elm/private that the lock has not, make", make, ["ELM PACKAGE FROM GIT", "elm/private"])

    # no cached list of Elm's packages and --offline: nothing is taken from git
    listing = os.path.join(cache, "registry.dat")
    saved = open(listing, "rb").read(); os.remove(listing)
    write_app({"alice/matrix": "1.0.0"})
    write_lock("alice/matrix", "1.0.0", "https://github.com/alice/matrix", "0" * 40, "sha256:" + "0" * 64)
    refused("no list of Elm's packages, make --offline", make + ["--offline"], ["NO LIST OF ELM PACKAGES", "alice/matrix", "--offline"])
    write_app()
    refused("no list of Elm's packages, install --offline", ["install", "alice/matrix", "1.0.0", "--offline"], ["NO LIST OF ELM PACKAGES", "alice/matrix"])
    refused("no list of Elm's packages, install elm/json --offline", ["install", "elm/json", "1.1.3", "--offline"], ["ELM PACKAGE FROM GIT", "elm/json"])
    open(listing, "wb").write(saved)

    # B2: a lock's source is its own repository; the mirror is that URL's
    files, other = matrix(3), matrix(666)
    own = remote.publish("alice/matrix", files, "1.0.0")
    foreign = remote.publish("mallory/matrix", other, "1.0.0")
    for url, commit in (("https://github.com/mallory/matrix", foreign), ("https://user:token@github.com/alice/matrix", own)):
        write_app({"alice/matrix": "1.0.0"})
        write_lock("alice/matrix", "1.0.0", url, commit, tree_hash(other if commit == foreign else files))
        refused("a lock source %s, make" % url, make, ["BAD FIRMIANA.LOCK", "git+" + url, "git+https://github.com/alice/matrix"])
        refused("a lock source %s, install" % url, ["install", "alice/matrix", "1.0.0"], ["BAD FIRMIANA.LOCK", "git+" + url])
    write_app()
    mirror = os.path.join(mirrors(), hashlib.sha256(b"https://github.com/alice/matrix").hexdigest() + ".git")
    case("after the foreign source: install takes the package's own repository", ["install", "alice/matrix", "1.0.0"], 0, ["Success!"],
         check=lambda: None if json.loads(lock_bytes())["packages"]["alice/matrix"]["commit"] == own and os.path.isfile(os.path.join(mirror, "HEAD"))
         and os.listdir(mirrors()) == [os.path.basename(mirror)] and not os.path.exists(os.path.join(home, "0.19.3", "git", "alice"))
         else "lock %r, mirrors %r" % (lock_bytes(), os.listdir(mirrors()) if os.path.isdir(mirrors()) else None))
    if not links: return

    # R2-1: symbolic links in the cache (lstat): the copy is taken again, what a link points to stays
    tree = os.path.join(cache, "alice", "matrix", "1.0.0")
    module = os.path.join(tree, "src", "Matrix.elm")
    outside = os.path.join(base, "outside"); shutil.rmtree(outside, ignore_errors=True)
    shutil.copytree(tree, outside)
    kept = snapshot(outside)

    def sound():
        links_left = [os.path.join(r, n) for r, ds, fs in os.walk(tree) for n in ds + fs if os.path.islink(os.path.join(r, n))]
        if os.path.islink(tree) or links_left: return "still a link: %r" % (links_left or tree)
        if open(module, "rb").read() != files["src/Matrix.elm"]: return "Matrix.elm is not the package's"
        if snapshot(outside) != kept: return "the files outside changed"

    os.remove(module); os.symlink(os.path.join(outside, "src", "Matrix.elm"), module)
    case("a file of the cache is a link to the same bytes outside", make, 0, ["> main.js"], check=sound)
    os.symlink(".", os.path.join(tree, "loop"))
    case("a link loop in the cache", make, 0, ["> main.js"], check=sound)
    shutil.rmtree(tree); os.symlink(outside, tree)
    case("the package's folder is a link", make, 0, ["> main.js"], check=sound)
    os.remove(os.path.join(tree, ".firmiana-tree")); os.symlink(os.path.join(outside, ".firmiana-tree"), os.path.join(tree, ".firmiana-tree"))
    case("the mark is a link, --offline", make + ["--offline"], 0, ["> main.js"], check=sound)


def prompts(say, k, exe, work, env_of):
    """R2-4: what every git call is given, whatever the user's environment says (a `git` before the real one on PATH writes it down)"""
    d = os.path.join(work, "prompts-" + k); shutil.rmtree(d, ignore_errors=True)
    bin_, app, log = os.path.join(d, "bin"), os.path.join(d, "app"), os.path.join(d, "git.log")
    os.makedirs(bin_); os.makedirs(os.path.join(app, "src"))
    open(os.path.join(bin_, "git"), "w").write('#!/bin/sh\necho "$GIT_TERMINAL_PROMPT $GCM_INTERACTIVE $*" >> "%s"\nexec %s "$@"\n' % (log, shutil.which("git")))
    os.chmod(os.path.join(bin_, "git"), 0o755)
    open(os.path.join(app, "elm.json"), "w").write(json.dumps(dict(APP, firmiana={}), indent=4))
    remote = Remote(os.path.join(work, k, "remote-prompts-" + k))
    remote.publish("alice/matrix", matrix(), "1.0.0")
    env = env_of(e1smoke.fresh_home(os.path.join(d, "home")))
    config = os.path.join(d, "gitconfig")
    open(config, "w").write('[url "file://%s/"]\n\tinsteadOf = https://github.com/\n[protocol "file"]\n\tallow = always\n' % remote.root)
    env.update(PATH=bin_ + ":" + env["PATH"], GIT_CONFIG_GLOBAL=config, GIT_TERMINAL_PROMPT="1", GCM_INTERACTIVE="always")
    p = subprocess.run(CAP + [exe, "install", "alice/matrix", "1.0.0"], cwd=app, env=env, input=b"y\n", capture_output=True)
    calls = open(log).read().splitlines() if os.path.exists(log) else []
    say(p.returncode == 0 and len(calls) > 3 and all(c.startswith("0 never -c credential.interactive=never ") for c in calls),
        "%s every git call: GIT_TERMINAL_PROMPT=0, GCM_INTERACTIVE=never, -c credential.interactive=never" % k,
        "exit %d, %d calls\n%s\n%s" % (p.returncode, len(calls), "\n".join(calls[:8]), (p.stdout + p.stderr).decode(errors="replace")[-1500:]))


def plain(say, exe, ref, work, env_of):
    """an elm.json project without a "firmiana" object: install and make, byte for byte as REF"""
    out = {}
    for k, e in (("new", exe), ("ref", ref)):
        d = os.path.join(work, "plain-" + k); shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src"))
        home = e1smoke.fresh_home(os.path.join(work, "plain-home-" + k))
        open(os.path.join(d, "elm.json"), "w").write(json.dumps(dict(APP, dependencies={"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}}), indent=4))
        open(os.path.join(d, "src", "Main.elm"), "w").write(MAIN.replace("import Matrix\n", "").replace("Matrix.size", "3"))
        steps = []
        for args, stdin in ((["install", "elm/json"], b"y\n"), (["install", "alice/matrix"], b"y\n"), (["make", "src/Main.elm", "--output=main.js"], b"")):
            p = subprocess.run(CAP + [e] + args, cwd=d, env=env_of(home), input=stdin, capture_output=True)
            steps.append((args, p.returncode, p.stdout.replace(d.encode(), b"DIR"), p.stderr.replace(d.encode(), b"DIR")))
        files = {os.path.relpath(os.path.join(r, f), d): open(os.path.join(r, f), "rb").read() for r, _, fs in os.walk(d) if "elm-stuff" not in r for f in fs}
        out[k] = (steps, files)
    for i, (args, *_rest) in enumerate(out["ref"][0]):
        say(out["new"][0][i] == out["ref"][0][i] and not crashed("t5/gitpkg", out["ref"][0][i][1]), "plain project, %s: %s byte for byte as %s" % (os.path.basename(exe), " ".join(args), os.path.basename(ref)), "%r\n%r" % (out["new"][0][i], out["ref"][0][i]))
    say(out["new"][1] == out["ref"][1], "plain project, %s: the files" % os.path.basename(exe) + " (elm.json, main.js) byte for byte", "%s %s" % (sorted(out["new"][1]), sorted(out["ref"][1])))


class GitStandin(socketserver.ThreadingTCPServer):
    """the server of winstand.exe by the name git.exe (winnative.py's protocol): Linux git, with the Windows paths of the arguments and
    of the folder as Linux has them (drive Z: is /)"""
    allow_reuse_address = daemon_threads = True

    def __init__(self, env):
        super().__init__(("127.0.0.1", 0), GitAsked)
        self.git_env, self.token, self.seen = env, secrets.token_hex(16), []
        threading.Thread(target=self.serve_forever, daemon=True).start()
        self.env = "%d:%s" % (self.server_address[1], self.token)


def unix(text):
    m = re.match(r"([A-Za-z]):\\(.*)$", text, re.S)
    return "/" + m.group(2).replace("\\", "/") if m and m.group(1).upper() == "Z" else text


class GitAsked(socketserver.StreamRequestHandler):
    def text(self):
        b = bytearray()
        while True:
            c = self.rfile.read(1)
            if c in (b"", b"\0"): return b.decode()
            b += c

    def handle(self):
        if self.text() != self.server.token: return
        _me, here = self.text(), self.text()
        args = [unix(self.text()) for _ in range(int(self.text()))]
        data = self.rfile.read(int(self.text()))
        self.server.seen.append(args)
        p = subprocess.run(CAP + ["git"] + args, cwd=unix(here), env=self.server.git_env, input=data, capture_output=True)
        self.wfile.write(struct.pack("<I", p.returncode & 0xffffffff) + struct.pack("<I", len(p.stdout)) + p.stdout + struct.pack("<I", len(p.stderr)) + p.stderr)


def wine(say, captured, dos, wenv, exe, ref, mingw, work, short=False):
    """winsmoke part gitpkg: the cases with fmn.exe under Wine (win) and the Linux compiler REF (ref): the same text, locks and
    cached trees, so the tree hashes are the same on Windows. git.exe is winstand.exe, which runs Linux git through GitStandin."""
    top = os.path.join(work, "gitpkg"); shutil.rmtree(top, ignore_errors=True); os.makedirs(top)
    gitbin, nogit = os.path.join(top, "gitbin"), os.path.join(top, "nogit"); os.makedirs(gitbin); os.makedirs(nogit)
    for tool in filter(shutil.which, ("systemd-run", "timeout")): os.symlink(shutil.which(tool), os.path.join(nogit, tool))     # winsmoke's captured finds them by PATH
    p = subprocess.run([mingw, "-O1", "-w", "-municode", os.path.join(HERE, "winstand.c"), "-o", os.path.join(gitbin, "git.exe"), "-static", "-lws2_32"], capture_output=True, text=True)
    if p.returncode: say(False, "gitpkg: winstand.exe as git.exe", p.stderr); return
    configs = {k: os.path.join(top, "gitconfig-" + k) for k in ("win", "ref")}
    for k in configs:
        open(configs[k], "w").write('[url "file://%s/"]\n\tinsteadOf = https://github.com/\n[protocol "file"]\n\tallow = always\n' % os.path.join(top, k, "remote"))
    server = GitStandin(dict(os.environ, GIT_CONFIG_GLOBAL=configs["win"], GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0"))
    dead = {"https_proxy": "http://127.0.0.1:9", "http_proxy": "http://127.0.0.1:9"}

    def run(k, args, cwd, home, git, stdin):
        if k == "win":
            env = dict(wenv, ELM_HOME=dos(home), FIRMIANA_STANDIN=server.env, WINEPATH=dos(gitbin if git else nogit), **dead)
            return captured(["wine", exe] + args, cwd, env, stdin)
        env = dict(e1smoke.env_for(home), GIT_CONFIG_GLOBAL=configs["ref"], GIT_CONFIG_NOSYSTEM="1", **dead)
        if not git: env["PATH"] = nogit
        return captured([ref] + args, cwd, env, stdin)

    # reports are filled to 80 columns and Wine's paths are longer: words are compared, with / in paths
    def shown(k, d): return dos(d) if k == "win" else d
    got = cases(say, run, ("win", "ref"), top, short, shown,
                lambda text: re.sub("-{2,}", "--", " ".join(text.replace("───>", "--->").replace("Z:\\", "\\").replace("\\", "/").split())))
    say(any("cat-file" in a for a in server.seen), "gitpkg: fmn.exe ran git through the stand-in (%d runs)" % len(server.seen))
    say(all(a[:2] == ["-c", "credential.interactive=never"] for a in server.seen), "gitpkg: every git call of fmn.exe has -c credential.interactive=never")
    server.shutdown()
    return got


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--new"); ap.add_argument("--work")
    ap.add_argument("--plain-ref", default=os.path.join(e1smoke.W, "bin", "elmficINTEG21"))
    a = ap.parse_args()
    work = os.path.abspath(a.work or tempfile.mkdtemp(prefix="gitpkgcmds.")); os.makedirs(work, exist_ok=True)
    exes = {"ref": os.path.abspath(a.compiler)}
    if a.new: exes["new"] = os.path.abspath(a.new)
    count = bad = 0

    def say(ok, text, detail=""):
        nonlocal count, bad
        count += 1; bad += not ok
        print(("ok   " if ok else "FAIL ") + text + ("" if ok or not detail else "\n" + detail[-3000:]), flush=True)

    remotes = {k: os.path.join(work, k, "remote") for k in exes}
    nogit = os.path.join(work, "nogit"); os.makedirs(nogit, exist_ok=True)

    def env_of(home, k=None, git=True):
        e = dict(e1smoke.env_for(home), https_proxy="http://127.0.0.1:9", http_proxy="http://127.0.0.1:9", GIT_CONFIG_NOSYSTEM="1")
        e.pop("GIT_TERMINAL_PROMPT", None)
        if k: e["GIT_CONFIG_GLOBAL"] = git_config(os.path.join(work, k), remotes[k])
        if not git: e["PATH"] = nogit
        return e

    def run(k, args, cwd, home, git, stdin):
        p = subprocess.run(CAP + [exes[k]] + args, cwd=cwd, env=env_of(home, k, git), input=stdin, capture_output=True)
        return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")

    cases(say, run, list(exes), work)
    for k, exe in exes.items():
        prompts(say, k, exe, work, lambda home: env_of(home))
    if os.path.exists(a.plain_ref):
        for k, exe in exes.items():
            plain(say, exe, a.plain_ref, os.path.join(work, "plain", k), lambda home: env_of(home))
    else:
        print("     no %s: the plain project is not compared" % a.plain_ref)
    print("gitpkgcmds: %d checks, %d failed" % (count, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
