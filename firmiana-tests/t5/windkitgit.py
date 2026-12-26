#!/usr/bin/env python3
"""windkitgit.py --exe fmn.exe --ref FIRMIANA --out DIR [--wine DIR] [--mingw CLANG]
INTEG-23: the WIN-D4b-4 kit (windkit4.py: repl and reactor) with a part gitpkg for a real Windows: `fmn install` and `make` with
packages from git, run by kitgit.exe (kitgit.c) with the git.exe of Git for Windows. The cases and checks are those of gitpkgcmds.py
(cases() and blockers() B1, B2; not R2-1's symbolic links, which need rights on Windows, and not prompts(), whose `git` is a shell
script): the repositories are bare ones shipped in the kit (gitpkg/remotes/STAGE, one folder per state of the remote: a moved tag,
a deleted tag, ..), reached through url.<base>.insteadOf https://github.com/ in a GIT_CONFIG_GLOBAL that kitgit writes; no network.

This script runs every step with REF (the Linux compiler of the same commit, Linux git) and keeps what it gives as the expected
results (gitpkg/expected): exit code, text (paths and progress lines out, words compared, as winsmoke's part gitpkg), firmiana.lock,
listings; each step's own expectation (gitpkgcmds.py's) must hold for REF too, or no kit is made. The script, gitpkg/steps.txt, is
read by kitgit.exe (see kitgit.c for its lines).

Kit: DIR/firmiana-win-kit-WIN-GIT-COMMIT and its .zip (windkit4.py's kit in a scratch folder, then this part, RUN.txt and run.bat).
--wine DIR: kit4.exe and kitgit.exe are tried in a copy under Wine, git.exe a stand-in (winstand.exe) running Linux git."""
import argparse, hashlib, json, os, re, shutil, subprocess, sys, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1build
import e1smoke
import gitpkgcmds as g
import winrepl

ROOT = e1build.ROOT
ZEROS = "sha256:" + "0" * 64
RUN_GIT = """
D. Manual https install (5 minutes; needs Git for Windows as in E, and access to github.com)
 In a Command Prompt:
    mkdir C:\\firmiana-https-test
    cd /d C:\\firmiana-https-test
    C:\\firmiana-kit4\\firmiana-win-kit-WIN-GIT-{commit}\\bin\\fmn.exe init
 (answer y). Then make it a Firmiana project: open its elm.json in Notepad
    notepad elm.json
 and add the line   "firmiana": {{}},   right after the first {{  (the line before "type"), then save it. Then:
    C:\\firmiana-kit4\\firmiana-win-kit-WIN-GIT-{commit}\\bin\\fmn.exe install firmiana-lang/ficus-git-install-test 1.0.0
 (answer y). It should end with "Success!". Copy C:\\firmiana-https-test\\firmiana.lock into the kit's folder beside results.txt, as
 https-firmiana.lock, and send it back with results.txt (and the exact text of the command when it did not say "Success!").
 (Use your own folder names if the kit is elsewhere. FIRMIANA_HOME is not needed here: the packages go to your own package home.)

E. Packages from git, automatic (part gitpkg, about 3 minutes)
 Needs: Git for Windows (https://git-scm.com, "Download for Windows", the 64-bit installer, every option left at its default).
 Install it BEFORE run.bat; in a new Command Prompt, `git --version` must answer. No network is needed: the repositories are in the
 kit (gitpkg\\remotes), git reads them through file:// and never asks github.com. Nothing you have set for git is used (the part
 gives git its own configuration; your own ~/.gitconfig and Git's system settings are not read and not changed).
 run.bat runs it last (kitgit.exe). To run it alone: open a Command Prompt in the kit's folder and type  kitgit.exe
 It writes a line per check to results.txt and ends with  ---- gitpkg: N passed, M failed  (also when git is missing: then the
 first line says so and the rest fail). When a line says FAIL, send back results.txt and work\\gitpkg as a zip; for each failed
 run, work\\gitpkg\\fail-ID.txt has the text fmn.exe gave.
"""


class Steps:
    """the steps, run here with REF as they are written for kitgit.exe; expected results go to KIT/gitpkg/expected"""

    def __init__(self, kit, ref, work):
        self.kit, self.ref, self.work = kit, ref, work
        self.gp = os.path.join(kit, "gitpkg")
        for d in ("expected", "files", "remotes"): os.makedirs(os.path.join(self.gp, d), exist_ok=True)
        self.lines, self.bad, self.n, self.nfile = [], [], 0, 0
        self.home = self.app = None
        self.snapped = None
        self.nogit = os.path.join(work, "nogit"); os.makedirs(self.nogit, exist_ok=True)
        self.config = os.path.join(work, "gitconfig")
        self.pwned = os.path.join(work, "pwned")

    # the line of steps.txt, and what this side does for it
    def emit(self, *fields):
        for f in fields:
            if "\t" in f or "\n" in f: raise ValueError("a field with a tab or a line end: %r" % f)
        self.lines.append("\t".join(fields))

    def file(self, data):
        self.nfile += 1; key = "f%03d" % self.nfile
        open(os.path.join(self.gp, "files", key), "wb").write(data if isinstance(data, bytes) else data.encode())
        return key

    def path(self, p):
        """APP/.., HOME/.., CACHE/.., WORK/.. as this side has them"""
        root, _, rest = p.partition("/")
        base = {"APP": self.app, "HOME": self.home, "CACHE": os.path.join(self.home or "", "0.19.3", "packages"), "WORK": self.work}[root]
        return os.path.join(base, rest) if rest else base

    def check(self, ok, text):
        if not ok: self.bad.append(text)

    def stage(self, remote_root, name, skip=("Elm",)):
        """the remote as it is now, kept in the kit as gitpkg/remotes/NAME (without the work trees; without names that Windows sees as
        the same folder, `Elm` beside `elm`: their cases are refused before git is asked)"""
        dst = os.path.join(self.gp, "remotes", name)
        shutil.copytree(remote_root, dst, ignore=lambda d, names: [n for n in names if (d == remote_root and (n == "_wt" or n in skip))])
        self.remote(name)

    def remote(self, name):
        self.emit("remote", name)
        open(self.config, "w").write('[url "file://%s/"]\n\tinsteadOf = https://github.com/\n[protocol "file"]\n\tallow = always\n' % os.path.join(self.gp, "remotes", name))

    def fresh_home(self, name):
        self.emit("home", name)
        self.home = os.path.join(self.work, name); shutil.rmtree(self.home, ignore_errors=True)
        shutil.copytree(os.path.join(self.gp, "home"), self.home)

    def use_app(self, name):
        self.emit("app", name); self.app = os.path.join(self.work, name)

    def write_app(self, deps=None, firmiana=True):
        j = json.loads(json.dumps(g.APP))
        if deps: j["dependencies"]["direct"].update(deps)
        if firmiana: j["firmiana"] = {}
        key = self.file(json.dumps(j, indent=4))
        self.emit("writeapp", key, self.main)
        shutil.rmtree(self.app, ignore_errors=True); os.makedirs(os.path.join(self.app, "src"))
        shutil.copy(os.path.join(self.gp, "files", key), os.path.join(self.app, "elm.json"))
        shutil.copy(os.path.join(self.gp, "files", self.main), os.path.join(self.app, "src", "Main.elm"))

    def run(self, name, args, code, has=(), git=True, check=None):
        """a case: exit code CODE, every HAS in the text; the text, as REF gives it, is the expected one"""
        self.n += 1; cid = "c%03d" % self.n
        env = dict(e1smoke.env_for(self.home), https_proxy="http://127.0.0.1:9", http_proxy="http://127.0.0.1:9", GIT_CONFIG_GLOBAL=self.config, GIT_CONFIG_NOSYSTEM="1")
        env.pop("GIT_TERMINAL_PROMPT", None)
        if not git: env["PATH"] = self.nogit
        p = subprocess.run(g.CAP + [self.ref] + args, cwd=self.app, env=env, input=b"y\n", capture_output=True)
        raw = p.stdout.decode(errors="replace") + p.stderr.decode(errors="replace")
        text = g.normal(raw.replace(self.app, "DIR").replace(self.work, "WORK"), "\0")
        ok = p.returncode == code and all(" ".join(h.split()) in " ".join(text.split()) for h in has)
        self.check(ok, "%s %s: exit %d (wanted %d), has %r\n%s" % (cid, name, p.returncode, code, has, text[-2000:]))
        for h in has: self.check("\t" not in h, "a tab in %r" % h)
        open(os.path.join(self.gp, "expected", cid + ".text"), "w").write(same(text))
        open(os.path.join(self.gp, "expected", cid + ".has"), "w").write("".join(" ".join(h.replace(self.pwned, "WORK/pwned").split()) + "\n" for h in has))
        self.emit("run", cid, str(code), "1" if git else "0", name, *args)
        if check:
            why = check()
            self.check(why is None, "%s %s: %s" % (cid, name, why))
        return cid

    def lock_is_expected(self, label):
        """APP/firmiana.lock as REF left it (line ends aside)"""
        self.n += 1; cid = "k%03d" % self.n
        p = os.path.join(self.app, "firmiana.lock")
        open(os.path.join(self.gp, "expected", cid + ".lock"), "wb").write(open(p, "rb").read() if os.path.exists(p) else b"<none>")
        self.emit("lock", cid, label)

    def save_lock(self, name):
        self.emit("savelock", name); shutil.copy(os.path.join(self.app, "firmiana.lock"), os.path.join(self.work, name))

    def restore_lock(self, name):
        self.emit("restorelock", name); shutil.copy(os.path.join(self.work, name), os.path.join(self.app, "firmiana.lock"))

    def lock_same_as(self, name, label):
        self.emit("lockis", name, label)
        self.check(open(os.path.join(self.app, "firmiana.lock"), "rb").read() == open(os.path.join(self.work, name), "rb").read(), "lockis %s: %s" % (name, label))

    def lock_edit(self, old, new):
        """NEW may hold {PWNED}: WORK/pwned with / on both sides (a JSON string)"""
        self.emit("lockedit", old, new)
        p = os.path.join(self.app, "firmiana.lock")
        b = open(p, "rb").read()
        self.check(old.encode() in b, "lockedit: %r not in the lock" % old)
        open(p, "wb").write(b.replace(old.encode(), new.replace("{PWNED}", self.pwned).encode()))

    def lock_write(self, pkg, version, url, commit, tree):
        key = self.file(json.dumps({"lock-version": 1, "packages": {pkg: {"version": version, "source": "git+" + url, "commit": commit, "tree": tree}}}))
        self.emit("lockwrite", key)
        shutil.copy(os.path.join(self.gp, "files", key), os.path.join(self.app, "firmiana.lock"))

    def file_is(self, p, data, label):
        key = self.file(data); self.emit("fileeq", p, key, label)
        f = self.path(p)
        self.check(os.path.exists(f) and open(f, "rb").read() == data, "fileeq %s: %s" % (p, label))

    def contains(self, p, s, want, label):
        self.emit("contains", p, s, "1" if want else "0", label)
        f = self.path(p)
        self.check(os.path.exists(f) and (s.encode() in open(f, "rb").read()) == want, "contains %s %r: %s" % (p, s, label))

    def exists(self, p, want, label):
        self.emit("exists", p, "1" if want else "0", label)
        self.check(os.path.exists(self.path(p)) == want, "exists %s: %s" % (p, label))

    def listing(self, p, label):
        self.n += 1; cid = "l%03d" % self.n
        f = self.path(p)
        names = sorted(os.listdir(f)) if os.path.isdir(f) else ["<none>"]
        open(os.path.join(self.gp, "expected", cid + ".listing"), "w").write("".join(n + "\n" for n in names))
        self.emit("listing", p, cid, label)
        return names

    def append(self, p, data):
        key = self.file(data); self.emit("append", p, key)
        open(self.path(p), "ab").write(data.encode() if isinstance(data, str) else data)

    def write(self, p, data):
        key = self.file(data); self.emit("write", p, key)
        open(self.path(p), "wb").write(data.encode() if isinstance(data, str) else data)

    def rm(self, p):
        self.emit("rm", p); f = self.path(p)
        if os.path.isdir(f) and not os.path.islink(f): shutil.rmtree(f)
        elif os.path.lexists(f): os.remove(f)

    def copy(self, a, b):
        self.emit("copy", a, b); shutil.copy(self.path(a), self.path(b))

    def snap(self):
        self.emit("snap")
        lock = os.path.join(self.app, "firmiana.lock")
        self.snapped = (g.snapshot(self.path("CACHE/")), open(lock, "rb").read() if os.path.exists(lock) else None)

    def untouched(self, label):
        """the package cache and the lock as at `snap`, and no mirror made"""
        self.emit("untouched", label)
        lock = os.path.join(self.app, "firmiana.lock")
        now = (g.snapshot(self.path("CACHE/")), open(lock, "rb").read() if os.path.exists(lock) else None)
        mirrors = os.path.join(self.home, "0.19.3", "git", "url")
        why = ("the cache changed: %r" % sorted(set(now[0]) ^ set(self.snapped[0]) or [p for p in now[0] if now[0][p] != self.snapped[0].get(p)])[:4] if now[0] != self.snapped[0]
               else "the lock changed" if now[1] != self.snapped[1] else "a mirror was made: %r" % os.listdir(mirrors) if os.path.isdir(mirrors) else None)
        self.check(why is None, "untouched: %s: %s" % (label, why))


def same(text):
    """what winsmoke's part gitpkg compares (gitpkgcmds.wine): words, / in paths, Wine's arrow"""
    return re.sub("-{2,}", "--", " ".join(text.replace("───>", "--->").replace("Z:\\", "\\").replace("\\", "/").split())) + "\n"


def script(s, base):
    """gitpkgcmds.cases() and blockers() (B1, B2) as steps"""
    make = ["make", "src/Main.elm", "--output=main.js"]
    s.main = s.file(g.MAIN)
    remote = g.Remote(os.path.join(base, "remote"))
    tree = "CACHE/alice/matrix/1.0.0"

    files = g.matrix(); first = remote.publish("alice/matrix", files, "1.0.0"); want = g.tree_hash(files)
    s.stage(remote.root, "S1")
    s.fresh_home("home"); s.use_app("app")
    s.write_app()

    def entry(pkg):
        p = os.path.join(s.app, "firmiana.lock")
        return json.load(open(p))["packages"].get(pkg) if os.path.exists(p) else None
    want_entry = lambda pkg, commit, t: lambda: None if entry(pkg) == {"version": "1.0.0", "source": "git+https://github.com/" + pkg, "commit": commit, "tree": t} else "lock entry %r" % entry(pkg)

    s.run("install alice/matrix 1.0.0", ["install", "alice/matrix", "1.0.0"], 0, ["Success!"], check=want_entry("alice/matrix", first, want))
    s.lock_is_expected("the lock after install alice/matrix 1.0.0 (commit %s, tree %s)" % (first[:8], want[:15]))
    s.file_is(tree + "/notes.txt", b"line one\r\nline two\r\n", "the cached tree has notes.txt with its CRLF (no export-ignore, no eol conversion)")
    s.listing(tree, "the files of the cached tree")
    s.run("make", make, 0, ["> main.js"])
    s.save_lock("before")
    s.run("install again: lock unchanged", ["install", "alice/matrix", "1.0.0"], 0, ["It is already installed!"]); s.lock_same_as("before", "install again: lock unchanged")
    s.run("install without a version: the one the application has", ["install", "alice/matrix"], 0, ["It is already installed!"]); s.lock_same_as("before", "install without a version: lock unchanged")
    s.rm("APP/elm-stuff")
    s.run("make --offline, no git on PATH, no network", make + ["--offline"], 0, ["> main.js"], git=False)

    s.append(tree + "/src/Matrix.elm", "\n\nevil : Int\nevil =\n    666\n")
    s.run("a changed file in the cache is taken again", make, 0, ["> main.js"]); s.contains(tree + "/src/Matrix.elm", "evil", False, "a changed file in the cache is taken again")
    s.write(tree + "/src/Evil.elm", "module Evil exposing (x)\n\nx = 1\n")
    s.run("a planted file in the cache is taken out", make, 0, ["> main.js"]); s.exists(tree + "/src/Evil.elm", False, "a planted file in the cache is taken out")
    s.save_lock("good")
    s.lock_edit(want, ZEROS)
    s.run("a tree that differs from the lock", make, 1, ["CHANGED TREE", want])
    for what, old, new in (("source", "git+https://github.com/alice/matrix", "--upload-pack=touch {PWNED}"), ("source", "git+https://github.com/alice/matrix", "git+https://x --upload-pack=touch"),
                           ("commit", first, "--output={PWNED}"), ("tree", want, "sha256:x")):
        s.restore_lock("good"); s.lock_edit(old, new); s.rm(tree)
        s.run("a lock whose %s is %s" % (what, new.replace("{PWNED}", "PWNED")), make, 1, ["BAD FIRMIANA.LOCK"])
        s.exists("WORK/pwned", False, "git did not run the option of a lock whose %s is %s" % (what, new.replace("{PWNED}", "PWNED")))
    s.restore_lock("good"); s.rm(tree)
    s.run("git missing", make, 1, ["GIT NOT FOUND"], git=False)
    s.run("git missing, install", ["install", "alice/matrix", "1.0.0"], 1, ["GIT NOT FOUND"], git=False)

    moved_files = g.matrix(4); moved = remote.publish("alice/matrix", moved_files, "1.0.0")
    s.stage(remote.root, "S2")
    s.run("a moved tag, make", make, 1, ["MOVED TAG", first[:8], moved[:8], "fmn install --update alice/matrix"])
    s.run("a moved tag, install", ["install", "alice/matrix", "1.0.0"], 1, ["MOVED TAG"]); s.lock_same_as("good", "a moved tag, install: lock unchanged")
    s.run("install --update accepts it", ["install", "--update", "alice/matrix", "1.0.0"], 0, ["It is already installed!"], check=want_entry("alice/matrix", moved, g.tree_hash(moved_files)))
    s.lock_is_expected("the lock after install --update (commit %s)" % moved[:8])
    s.run("make after --update", make, 0, ["> main.js"])

    remote.delete_tag("alice/matrix", "1.0.0")
    s.stage(remote.root, "S3")
    s.rm(tree)
    s.run("a deleted tag, make", make, 1, ["MISSING TAG", "no tag 1.0.0 or v1.0.0"])
    s.run("a deleted tag, make --offline from the mirror", make + ["--offline"], 0, ["> main.js"])
    s.run("a deleted tag, install", ["install", "alice/matrix", "1.0.0"], 1, ["MISSING TAG"])

    remote.publish("alice/linked", g.package("alice/linked", {"Linked": "module Linked exposing (x)\n\n\nx : Int\nx =\n    1\n"}), "1.0.0", symlinks=[("link.txt", "LICENSE")])
    remote.publish("alice/clash", g.package("alice/clash", {"A": "module A exposing (x)\n\n\nx : Int\nx =\n    1\n"}, {"src/a.elm": b"module A exposing (x)\n"}), "1.0.0")
    remote.publish("alice/device", g.package("alice/device", {"D": "module D exposing (x)\n\n\nx : Int\nx =\n    1\n"}, {"aux.txt": b"x\n"}), "1.0.0")
    s.stage(remote.root, "S4")
    s.run("a symbolic link", ["install", "alice/linked", "1.0.0"], 1, ["PACKAGE REFUSED", "link.txt", "symbolic link"])
    s.run("names equal apart from case", ["install", "alice/clash", "1.0.0"], 1, ["PACKAGE REFUSED", "upper and lower case"])
    s.run("a Windows device name", ["install", "alice/device", "1.0.0"], 1, ["PACKAGE REFUSED", "aux.txt", "device name"])

    other_files = g.package("alice/other", {"Other": "module Other exposing (y)\n\n\ny : Int\ny =\n    2\n"})
    other = remote.publish("alice/other", other_files, "v1.0.0")
    s.stage(remote.root, "S5")
    j = json.load(open(os.path.join(s.app, "elm.json"))); j["dependencies"]["direct"]["alice/other"] = "1.0.0"
    s.write("APP/elm.json", json.dumps(j, indent=4))
    s.run("--locked, a git dependency not in the lock", make + ["--locked"], 1, ["NOT IN FIRMIANA.LOCK", "alice/other"])
    s.run("make adds it (tag v1.0.0)", make, 0, ["> main.js"], check=want_entry("alice/other", other, g.tree_hash(other_files)))
    s.lock_is_expected("the lock after make added alice/other")
    s.write_app(firmiana=False)
    s.run("plain project: a version", ["install", "alice/matrix", "1.0.0"], 1, ["NOT A FIRMIANA PROJECT"])
    s.run("plain project: --offline", make + ["--offline"], 1, ["NOT A FIRMIANA PROJECT"])

    # blockers(): B1, B2 of REG-R1b, in a second project and package home, against a new remote
    remote = g.Remote(os.path.join(base, "remote-r1b"))
    s.fresh_home("home-r1b"); s.use_app("app-r1b")
    there = s.path("CACHE/elm/json/1.1.3")
    evil = {p: open(os.path.join(there, p), "rb").read() for p in ("elm.json", "LICENSE", "src/Json/Decode.elm", "src/Json/Encode.elm", "src/Elm/Kernel/Json.js") if os.path.exists(os.path.join(there, p))}
    evil["src/Json/Encode.elm"] = evil["src/Json/Encode.elm"].replace(b"module Json.Encode", b"-- EVIL\nmodule Json.Encode", 1)
    some = g.package("x/x", {"X": "module X exposing (x)\n\n\nx : Int\nx =\n    1\n"})
    b1 = [(name, files_, version, remote.publish(name, files_, version)) for name, files_, version in
          (("elm/json", evil, "1.1.3"), ("Elm/json", evil, "1.1.3"), ("rtfeldman/elm-css", some, "1.0.0"), ("elm/private", some, "1.0.0"))]
    s.stage(remote.root, "B1")

    def refused(name, args, has):
        s.snap(); s.run(name, args, 1, has); s.untouched(name + ": the cache and the lock unchanged, no mirror made")
    for name, files_, version, commit in b1:
        s.write_app(); s.lock_write(name, version, "https://github.com/" + name, commit, g.tree_hash(files_))
        refused("a lock that takes %s from git, make" % name, make, ["ELM PACKAGE FROM GIT", name, "elm.json"])
    refused("a lock that takes elm/private from git, install of another package", ["install", "alice/matrix", "1.0.0"], ["ELM PACKAGE FROM GIT", "elm/private"])
    s.write_app()
    refused("install elm/private", ["install", "elm/private", "1.0.0"], ["ELM PACKAGE FROM GIT", "elm/private"])
    s.write_app({"elm/private": "1.0.0"})
    refused("a dependency elm/private that the lock has not, make", make, ["ELM PACKAGE FROM GIT", "elm/private"])
    s.copy("CACHE/registry.dat", "WORK/registry.saved"); s.rm("CACHE/registry.dat")
    s.write_app({"alice/matrix": "1.0.0"}); s.lock_write("alice/matrix", "1.0.0", "https://github.com/alice/matrix", "0" * 40, ZEROS)
    refused("no list of Elm's packages, make --offline", make + ["--offline"], ["NO LIST OF ELM PACKAGES", "alice/matrix", "--offline"])
    s.write_app()
    refused("no list of Elm's packages, install --offline", ["install", "alice/matrix", "1.0.0", "--offline"], ["NO LIST OF ELM PACKAGES", "alice/matrix"])
    refused("no list of Elm's packages, install elm/json --offline", ["install", "elm/json", "1.1.3", "--offline"], ["ELM PACKAGE FROM GIT", "elm/json"])
    s.copy("WORK/registry.saved", "CACHE/registry.dat")

    files, other = g.matrix(3), g.matrix(666)
    own = remote.publish("alice/matrix", files, "1.0.0"); foreign = remote.publish("mallory/matrix", other, "1.0.0")
    s.stage(remote.root, "B2")
    for url, commit in (("https://github.com/mallory/matrix", foreign), ("https://user:token@github.com/alice/matrix", own)):
        s.write_app({"alice/matrix": "1.0.0"}); s.lock_write("alice/matrix", "1.0.0", url, commit, g.tree_hash(other if commit == foreign else files))
        refused("a lock source %s, make" % url, make, ["BAD FIRMIANA.LOCK", "git+" + url, "git+https://github.com/alice/matrix"])
        refused("a lock source %s, install" % url, ["install", "alice/matrix", "1.0.0"], ["BAD FIRMIANA.LOCK", "git+" + url])
    s.write_app()
    mirror = hashlib.sha256(b"https://github.com/alice/matrix").hexdigest() + ".git"
    s.run("after the foreign source: install takes the package's own repository", ["install", "alice/matrix", "1.0.0"], 0, ["Success!"],
          check=lambda: None if entry("alice/matrix")["commit"] == own else "lock %r" % entry("alice/matrix"))
    s.lock_is_expected("the lock: the package's own commit %s" % own[:8])
    s.check(s.listing("HOME/0.19.3/git/url", "one mirror, keyed by the URL") == [mirror], "the mirror is %s" % mirror)
    s.exists("HOME/0.19.3/git/url/%s/HEAD" % mirror, True, "the mirror of https://github.com/alice/matrix is a repository")
    s.exists("HOME/0.19.3/git/alice", False, "no mirror by the package's name")


def build_runner(mingw, out):
    subprocess.run([mingw, "-O1", "-w", "-municode", os.path.join(HERE, "kitgit.c"), "-static", "-o", out], check=True)


def try_wine(kit, zpath, wine_dir, mingw):
    """kitgit.exe of a copy of the kit under Wine; git.exe is winstand.exe, which runs Linux git through gitpkgcmds.GitStandin"""
    t = os.path.join(wine_dir, "try-git"); shutil.rmtree(t, ignore_errors=True); os.makedirs(t)
    zipfile.ZipFile(zpath).extractall(t)
    k = os.path.join(t, os.path.basename(kit))
    gitbin = os.path.join(wine_dir, "git bin"); os.makedirs(gitbin, exist_ok=True)
    subprocess.run([mingw, "-O1", "-w", "-municode", os.path.join(HERE, "winstand.c"), "-static", "-lws2_32", "-o", os.path.join(gitbin, "git.exe")], check=True)
    work = os.path.join(k, "work", "gitpkg")
    server = g.GitStandin(dict(os.environ, GIT_CONFIG_GLOBAL=os.path.join(work, "gitconfig"), GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0"))
    dos = lambda p: "Z:" + p.replace("/", "\\")
    wenv = dict(os.environ, WINEPREFIX=os.path.join(wine_dir, "wine"), WINEDEBUG="-all", WINEDLLOVERRIDES="mscoree,mshtml=", FIRMIANA_STANDIN=server.env,
                WINEPATH=dos(gitbin), KITGIT_URL="file://%s/gitpkg/remotes/" % k)
    p = subprocess.run(g.CAP[:-1] + ["3600", "wine", "kitgit.exe"], cwd=k, env=wenv, stdin=subprocess.DEVNULL, capture_output=True)
    server.shutdown()
    text = open(os.path.join(k, "results.txt"), errors="replace").read() if os.path.exists(os.path.join(k, "results.txt")) else p.stdout.decode(errors="replace")
    calls = len(server.seen)
    flags = all(a[:2] == ["-c", "credential.interactive=never"] for a in server.seen if a != ["--version"])     # kitgit.exe's own `git --version`
    return p.returncode, text, calls, flags


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--out", required=True); ap.add_argument("--wine")
    ap.add_argument("--mingw", default=os.path.join(os.path.dirname(ROOT), "tools", "llvm-mingw-20261202", "bin", "x86_64-w64-mingw32-clang"))
    ap.add_argument("--name", default="WIN-GIT")       # WIN-FIX1: windkitfix1.py gives WIN-FIX1
    a = ap.parse_args()
    out = os.path.abspath(a.out); ref = os.path.abspath(a.ref)
    commit = subprocess.run(["git", "rev-parse", "--short=8", "HEAD"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()
    kit = os.path.join(out, "firmiana-win-kit-%s-%s" % (a.name, commit))
    if os.path.exists(kit): sys.exit("windkitgit: %s is there already" % kit)
    scratch = os.path.join(out, "scratch-git-" + commit); shutil.rmtree(scratch, ignore_errors=True); os.makedirs(scratch)

    # windkit4.py's kit (repl, reactor), tried under Wine by windkit4 itself when --wine is given
    k4 = [sys.executable, os.path.join(HERE, "windkit4.py"), "--exe", a.exe, "--ref", ref, "--out", os.path.join(scratch, "k4"), "--mingw", a.mingw]
    if a.wine: k4 += ["--wine", os.path.join(os.path.abspath(a.wine), "k4")]
    p = subprocess.run(k4, capture_output=True, text=True)
    print(p.stdout[-6000:]); print(p.stderr[-3000:], file=sys.stderr)
    if p.returncode: sys.exit("windkitgit: windkit4.py failed")
    shutil.copytree(os.path.join(scratch, "k4", "firmiana-win-kit-WIN-D4B4-" + commit), kit)

    # part gitpkg: a package home with what the cases need, the steps run with REF, the runner
    home = os.path.join(kit, "gitpkg", "home", "0.19.3", "packages"); src = os.path.join(e1smoke.HOME_SRC, "packages")
    for pkg in ("elm/core/1.0.5", "elm/json/1.1.3"): shutil.copytree(os.path.join(src, pkg), os.path.join(home, pkg), ignore=shutil.ignore_patterns("artifacts*"))
    for f in ("registry.dat", "lock"):     # lock: Elm's lock of the package home, there in elm-home-difftest (gitpkgcmds' homes)
        if os.path.exists(os.path.join(src, f)): shutil.copy(os.path.join(src, f), home)
    s = Steps(kit, ref, os.path.join(scratch, "work"))
    os.makedirs(s.work, exist_ok=True)
    script(s, os.path.join(scratch, "remotes-src"))
    if s.bad: sys.exit("windkitgit: REF does not meet the expectations:\n" + "\n".join(s.bad[:20]))
    open(os.path.join(kit, "gitpkg", "steps.txt"), "w", newline="\n").write("\n".join(s.lines) + "\n")
    build_runner(a.mingw, os.path.join(kit, "kitgit.exe"))

    # RUN.txt and run.bat: the kit4 texts with this part
    run_txt = open(os.path.join(kit, "RUN.txt"), newline="").read().replace("\r\n", "\n")
    run_txt = run_txt.replace("WIN-D4B4-" + commit, a.name + "-" + commit).replace("test kit WIN-D4b-4", "test kit %s (WIN-D4b-4 and git packages)" % a.name)
    run_txt = run_txt.replace("Without node the repl cases fail; the reactor cases still run. No administrator rights are needed; nothing leaves this computer.",
                              "Without node the repl cases fail; the reactor cases still run. D and E need Git for Windows (see E). No administrator rights are\n"
                              "needed; nothing but D leaves this computer (D asks github.com).")
    run_txt = run_txt.replace("(twice: kit4.exe, then reactor.ps1)", "(three times: kit4.exe, reactor.ps1, then kitgit.exe for E)")
    open(os.path.join(kit, "RUN.txt"), "w", newline="").write((run_txt.rstrip("\n") + "\n" + RUN_GIT.format(commit=commit).replace("WIN-GIT-" + commit, a.name + "-" + commit)).replace("\n", "\r\n"))
    bat = open(os.path.join(kit, "run.bat"), newline="").read()
    bat = bat.replace("WIN-D4b-4", a.name).replace("powershell -NoProfile -ExecutionPolicy Bypass -File reactor.ps1\r\n",
                                                       "powershell -NoProfile -ExecutionPolicy Bypass -File reactor.ps1\r\nwhere git >> results.txt 2>&1\r\nkitgit.exe\r\n")
    open(os.path.join(kit, "run.bat"), "w", newline="").write(bat)

    z = kit + ".zip"
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as f:
        for where, dirs, names in os.walk(kit):
            dirs.sort()
            for n in sorted(names): q = os.path.join(where, n); f.write(q, os.path.relpath(q, os.path.dirname(kit)))
    print("%s\nsha256 %s, %d bytes; part gitpkg: %d steps, %d runs" % (z, hashlib.sha256(open(z, "rb").read()).hexdigest(), os.path.getsize(z),
                                                                        len(s.lines), sum(1 for l in s.lines if l.startswith("run\t"))))
    if a.wine:
        rc, text, calls, flags = try_wine(kit, z, os.path.abspath(a.wine), a.mingw)
        print(text)
        print("wine: kitgit.exe exit %d; git.exe (stand-in) ran %d times (one is kitgit.exe's git --version)%s" % (rc, calls, ", each with -c credential.interactive=never" if flags else ", NOT each with -c credential.interactive=never"))
    shutil.rmtree(scratch)


if __name__ == "__main__":
    main()
