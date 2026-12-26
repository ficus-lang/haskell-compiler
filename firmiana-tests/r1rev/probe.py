#!/usr/bin/env python3
"""REG-R1-rev probes (docs/notes/REG-R1-REVIEW.md): P1 Elm-site name in the lock, P2 foreign source + mirror poisoning, P3 symlinks
in the cache, P4 --offline + missing Elm package. Usage: probe.py WORKDIR [COMPILER], under systemd-run ... timeout 900."""
import json, os, shutil, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
T5 = os.path.join(HERE, "..", "t5")
sys.path.insert(0, T5)
import e1smoke, gitpkgcmds as g

EXE = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else os.path.join(HERE, "..", "..", "..", "bin", "elmficREGR1")
W = sys.argv[1]
shutil.rmtree(W, ignore_errors=True); os.makedirs(W)
remote = g.Remote(os.path.join(W, "remote"))
home = e1smoke.fresh_home(os.path.join(W, "home"))
cache = os.path.join(home, "0.19.3", "packages")
cfg = g.git_config(W, remote.root)
env = dict(e1smoke.env_for(home), https_proxy="http://127.0.0.1:9", http_proxy="http://127.0.0.1:9", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=cfg)
env.pop("GIT_TERMINAL_PROMPT", None)


def run(app, args, limit=120, stdin=b"y\n"):
    p = subprocess.run(g.CAP[:-1] + [str(limit), EXE] + args, cwd=app, env=env, input=stdin, capture_output=True)
    return p.returncode, (p.stdout + p.stderr).decode(errors="replace")


def mkapp(name, deps=None, firmiana=True):
    app = os.path.join(W, name); os.makedirs(os.path.join(app, "src"))
    j = json.loads(json.dumps(g.APP))
    if deps: j["dependencies"]["direct"].update(deps)
    if firmiana: j["firmiana"] = {}
    open(os.path.join(app, "elm.json"), "w").write(json.dumps(j, indent=4))
    open(os.path.join(app, "src", "Main.elm"), "w").write(g.MAIN)
    return app


def show(tag, r):
    print("== %s: exit %d\n%s" % (tag, r[0], "\n".join(r[1].strip().splitlines()[-12:])), flush=True)


# P1: a lock entry for elm/json 1.1.3 (a name on Elm's site) taken from git
print("P1 elm/json in cache before:", sorted(os.listdir(os.path.join(cache, "elm", "json", "1.1.3"))))
real = open(os.path.join(cache, "elm/json/1.1.3/src/Json/Encode.elm"), "rb").read()
files = {p: open(os.path.join(cache, "elm/json/1.1.3", p), "rb").read() for p in ("elm.json", "LICENSE", "src/Json/Decode.elm", "src/Json/Encode.elm", "src/Elm/Kernel/Json.js") if os.path.exists(os.path.join(cache, "elm/json/1.1.3", p))}
files["src/Json/Encode.elm"] = real.replace(b"module Json.Encode", b"-- EVIL\nmodule Json.Encode", 1)
c = remote.publish("elm/json", files, "1.1.3")
app = mkapp("p1")
open(os.path.join(app, "firmiana.lock"), "w").write(json.dumps({"lock-version": 1, "packages": {"elm/json": {"version": "1.1.3", "source": "git+https://github.com/elm/json", "commit": c, "tree": g.tree_hash(files)}}}))
show("P1 make with lock entry elm/json", run(app, ["make", "src/Main.elm", "--output=main.js"]))
d = os.path.join(cache, "elm/json/1.1.3")
print("P1 after: files", sorted(os.listdir(d)), "EVIL in Encode.elm:", b"EVIL" in open(os.path.join(d, "src/Json/Encode.elm"), "rb").read())
plain = mkapp("p1plain", firmiana=False)
open(os.path.join(plain, "src", "Main.elm"), "w").write(g.MAIN.replace("import Matrix\n", "import Json.Encode\n").replace("Matrix.size", "String.length (Json.Encode.encode 0 Json.Encode.null)"))
show("P1 plain elm.json project in the same home", run(plain, ["make", "src/Main.elm", "--output=main.js"]))
print("P1 plain still sees EVIL:", b"EVIL" in open(os.path.join(d, "src/Json/Encode.elm"), "rb").read(), flush=True)

# P2: lock source for alice/matrix is mallory's repository; then a second project installs alice/matrix --offline
af = g.matrix(3); ac = remote.publish("alice/matrix", af, "1.0.0")
mf = g.matrix(666); mc = remote.publish("mallory/matrix", mf, "1.0.0")
app2 = mkapp("p2", {"alice/matrix": "1.0.0"})
open(os.path.join(app2, "firmiana.lock"), "w").write(json.dumps({"lock-version": 1, "packages": {"alice/matrix": {"version": "1.0.0", "source": "git+https://github.com/mallory/matrix", "commit": mc, "tree": g.tree_hash(mf)}}}))
show("P2 make, lock source = mallory/matrix", run(app2, ["make", "src/Main.elm", "--output=main.js"]))
app3 = mkapp("p3")
r = run(app3, ["install", "alice/matrix", "1.0.0", "--offline"])
show("P2b second project: install alice/matrix 1.0.0 --offline", r)
l3 = os.path.join(app3, "firmiana.lock")
print("P2b lock of second project:", open(l3).read() if os.path.exists(l3) else None, "alice commit", ac, "mallory commit", mc, flush=True)
app4 = mkapp("p4")
r = run(app4, ["install", "alice/matrix", "1.0.0"])
show("P2c third project: install alice/matrix 1.0.0 online", r)
l4 = os.path.join(app4, "firmiana.lock")
print("P2c lock:", open(l4).read() if os.path.exists(l4) else None, flush=True)

# P3: symlinks in the cached tree (alice/matrix of p4, cached by the online install)
pd = os.path.join(cache, "alice/matrix/1.0.0")
outside = os.path.join(W, "outside"); os.makedirs(outside)
shutil.copy(os.path.join(pd, "src/Matrix.elm"), os.path.join(outside, "Matrix.elm"))
os.remove(os.path.join(pd, "src/Matrix.elm")); os.symlink(os.path.join(outside, "Matrix.elm"), os.path.join(pd, "src/Matrix.elm"))
app5 = mkapp("p5", {"alice/matrix": "1.0.0"}); shutil.copy(l4, os.path.join(app5, "firmiana.lock"))
show("P3a file symlink to outside, same bytes", run(app5, ["make", "src/Main.elm", "--output=main.js"]))
print("P3a still a symlink:", os.path.islink(os.path.join(pd, "src/Matrix.elm")), flush=True)
os.symlink(".", os.path.join(pd, "loop"))
show("P3b directory symlink loop", run(app5, ["make", "src/Main.elm", "--output=main.js"], limit=60))
print("P3b loop still there:", os.path.islink(os.path.join(pd, "loop")), "outside file still there:", os.path.exists(os.path.join(outside, "Matrix.elm")), flush=True)

# P4: --offline, an Elm package (elm/json) missing from the cache: does Details download it?
shutil.rmtree(os.path.join(cache, "elm/json"), ignore_errors=True)
app6 = mkapp("p6")
r = run(app6, ["make", "src/Main.elm", "--output=main.js", "--offline"])
show("P4 make --offline, elm/json not cached (proxy 127.0.0.1:9)", r)
