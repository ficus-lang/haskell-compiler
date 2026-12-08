#!/usr/bin/env python3
"""GUI-R1: `ficus make --output=NAME.gui` (terminal/src/GuiApp.hs), checked byte for byte against gui-host/docs/PAYLOAD.md.

  run.py --elm BIN [--elm-home DIR] [--run]      (needs WASI_SDK_PATH)

BIN is copied to a scratch prefix as bin/ficus, with share/ficus/gui-host beside it: a made-up host for the payload checks,
so that they need no GUI build. When ../gui-host/dist/gui-host exists, the app is also compared with what that host's own
`pack` writes. --run (not in the gate) packs the test host of ../gui-host/build with a Browser program, runs the app under
headless weston with gui-host's player, and compares its result with the same host on the plain page.
"""
import argparse, json, os, shutil, struct, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
W = os.path.dirname(REPO)
GUI = os.path.join(W, "gui-host")

ap = argparse.ArgumentParser()
ap.add_argument("--elm", required=True)
ap.add_argument("--elm-home")
ap.add_argument("--run", action="store_true")
args = ap.parse_args()

S = tempfile.mkdtemp(prefix="guiapp.", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
count = failed = 0


def check(name, ok, detail=""):
    global count, failed
    count += 1
    if ok:
        print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name + (": " + str(detail)[-600:] if detail else ""))


def read(p):
    with open(p, "rb") as f:
        return f.read()


def write(p, data, mode=None):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode())
    if mode is not None:
        os.chmod(p, mode)


# the prefix
FICUS = os.path.join(S, "prefix", "bin", "ficus")
HOST = os.path.join(S, "prefix", "share", "ficus", "gui-host")
os.makedirs(os.path.dirname(FICUS))
shutil.copy(os.path.abspath(args.elm), FICUS)
os.chmod(FICUS, 0o755)
FAKE = b"\x7fELF made-up host\x00" + bytes(range(256)) * 300
write(HOST, FAKE, 0o755)

home = args.elm_home
if not home:
    home = os.path.join(S, "home")
    shutil.copytree(os.path.join(W, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
elif os.path.basename(home.rstrip("/")) == "0.19.3":
    home = os.path.dirname(home.rstrip("/"))
env = dict(os.environ, FICUS_HOME=home, ELM_HOME=home, TMPDIR=S)


def ficus(cwd, *a, umask=None):
    return subprocess.run([FICUS, "make"] + list(a), cwd=cwd, env=env, capture_output=True, text=True, timeout=600,
                          preexec_fn=(lambda: os.umask(umask)) if umask is not None else None)


def payload(path):
    """PAYLOAD.md read independently; returns (host, page, gui.json, id) or raises AssertionError"""
    data = read(path)
    assert len(data) >= 64, "too short"
    t = data[-64:]
    page_off, page_len, json_off, json_len, id_off, id_len, version, reserved = struct.unpack("<6Q2I", t[:56])
    assert t[56:] == b"FICUSGUI", "magic %r" % t[56:]
    assert version == 2, "version %d" % version
    assert reserved == 0, "reserved %d" % reserved
    assert page_len >= 1, "empty page"
    assert json_off == page_off + page_len, "json_off"
    assert id_off == json_off + json_len, "id_off"
    assert id_off + id_len == len(data) - 64, "the id does not end at the trailer"
    assert 1 <= id_len <= 63, "id_len %d" % id_len
    return data[:page_off], data[page_off:json_off], data[json_off:id_off], data[id_off:id_off + id_len]


def app(name, path, host, page, gui, ident):
    try:
        h, p, j, i = payload(path)
    except (AssertionError, OSError) as e:
        check(name, False, e)
        return
    wrong = [w for w, a, b in (("host", h, host), ("page", p, page), ("gui.json", j, gui), ("id", i, ident)) if a != b]
    mode = os.stat(path).st_mode & 0o7777
    if mode != 0o755:
        wrong.append("mode %o" % mode)
    check(name, not wrong, "differs: " + ", ".join(wrong) + " (id %r, gui.json %r)" % (i, j[:200]))


def refused(name, cwd, title, out, *a):
    if out and os.path.exists(os.path.join(cwd, out)):
        os.remove(os.path.join(cwd, out))
    r = ficus(cwd, *a)
    text = r.stdout + r.stderr
    check(name, r.returncode != 0 and title in text and not (out and os.path.isfile(os.path.join(cwd, out))), text)


# the project: `ficus init`'s browser program
P = os.path.join(S, "proj")
os.makedirs(P)
r = subprocess.run([FICUS, "init"], cwd=P, env=env, input="y\n", capture_output=True, text=True, timeout=600)
check("ficus init", r.returncode == 0, r.stdout + r.stderr)
MANIFEST = read(os.path.join(P, "elm.json")).decode()
r = ficus(P, "src/Main.fic")
check("the default index.html", r.returncode == 0 and os.path.isfile(P + "/index.html"), r.stdout + r.stderr)
PAGE = read(P + "/index.html")

r = ficus(P, "src/Main.fic", "--output=My_App é.gui", umask=0o077)
check("make --output=NAME.gui", r.returncode == 0 and "My_App é.gui" in r.stdout + r.stderr, r.stdout + r.stderr)
app("payload: host, the default page, no gui.json, id from the output name, mode 0755 under umask 077",
    P + "/My_App é.gui", FAKE, PAGE, b"", b"my-app")
ficus(P, "src/Main.fic", "--output=out/deep/x.gui", "--id=--Hello,  World!!")
app("--id, sanitized; the output directory is made", P + "/out/deep/x.gui", FAKE, PAGE, b"", b"hello-world")
ficus(P, "src/Main.fic", "--output=x.gui", "--id=" + "a" * 62 + " bcd")
app("id: cut at 63 characters, then the trailing - dropped", P + "/x.gui", FAKE, PAGE, b"", b"a" * 62)
r = ficus(P, "src/Main.fic", "--output=x.gui", "--target=wasm")
check("--target=wasm", r.returncode == 0, r.stdout + r.stderr)
app("--target=wasm: the same app, replaced in place", P + "/x.gui", FAKE, PAGE, b"", b"x")
r = ficus(P + "/src", "Main.fic", "--output=sub.gui")
app("from a subdirectory of the project", P + "/src/sub.gui", FAKE, PAGE, b"", b"sub")
check("no temporary files left", not [f for d in (P, P + "/src", P + "/out/deep") for f in os.listdir(d) if ".tmp" in f])

# gui.json: the raw bytes of "ficus"."gui"
GUIJSON = ('{ "ports" :{\n      "askOpen": {"service": "dialog.open", "reply": "opened"},\n'
           '      "readFile": {"reply": "fileRead", "service": "file.read", "extra": [1, "}"]}\n    }, "later": null }')


def with_ficus(value):
    end = MANIFEST.rstrip()
    assert end.endswith("}")
    return end[:-1].rstrip() + ',\n    "ficus": ' + value + "\n}\n"


write(P + "/elm.json", with_ficus('{ "other": "x", "gui": ' + GUIJSON + " }"))
r = ficus(P, "src/Main.fic", "--output=j.gui")
app("gui.json from elm.json, byte for byte", P + "/j.gui", FAKE, PAGE, GUIJSON.encode(), b"j")
os.rename(P + "/elm.json", P + "/ficus.json")
r = ficus(P, "src/Main.fic", "--output=k.gui")
app("gui.json from ficus.json", P + "/k.gui", FAKE, PAGE, GUIJSON.encode(), b"k")
os.rename(P + "/ficus.json", P + "/elm.json")
write(P + "/elm.json", with_ficus('{ "c-ffi": {} }'))
ficus(P, "src/Main.fic", "--output=n.gui")
app('"ficus" without "gui": no gui.json', P + "/n.gui", FAKE, PAGE, b"", b"n")
for what, value in (("a string", '"ports"'), ("a port without reply", '{"ports": {"a": {"service": "dialog.open"}}}'),
                    ("ports a list", '{"ports": []}')):
    write(P + "/elm.json", with_ficus('{ "gui": ' + value + " }"))
    refused("bad gui.json (%s) refused" % what, P, "BAD GUI SETTINGS", "bad.gui", "src/Main.fic", "--output=bad.gui")
write(P + "/elm.json", MANIFEST)

# a host that already carries a payload is cut at page_off
shutil.copy(P + "/j.gui", HOST)
ficus(P, "src/Main.fic", "--output=again.gui")
app("a packed app as the host: only its host part is copied", P + "/again.gui", FAKE, PAGE, b"", b"again")
write(HOST, FAKE, 0o755)

# refusals
refused("an output name without a usable id", P, "NO APP ID", "___.gui", "src/Main.fic", "--output=___.gui")
refused("--id without a usable character", P, "NO APP ID", "r.gui", "src/Main.fic", "--output=r.gui", "--id=é!")
refused("--target=native", P, "NATIVE GUI APP", "r.gui", "src/Main.fic", "--output=r.gui", "--target=native")
refused("--debug", P, "DEBUG WITH A GUI APP", "r.gui", "src/Main.fic", "--output=r.gui", "--debug")
refused("--id with another output", P, "ID WITHOUT A GUI APP", "r.html", "src/Main.fic", "--output=r.html", "--id=x")
refused("no entry file", P, "GUI APP ENTRY", "r.gui", "--output=r.gui")
shutil.copy(os.path.join(REPO, "ficus-tests", "webhtml", "src", "Hello.fic"), P + "/src/Hello.fic")
refused("a Cli.program", P, "COMMAND LINE PROGRAM AS A GUI APP", "r.gui", "src/Hello.fic", "--output=r.gui")
os.makedirs(P + "/d.gui")
refused("the output is a directory", P, "OUTPUT IS A DIRECTORY", None, "src/Main.fic", "--output=d.gui")
os.remove(HOST)
refused("no share/ficus/gui-host", P, "NO GUI HOST", "r.gui", "src/Main.fic", "--output=r.gui")
r = ficus(P, "src/Main.fic", "--output=r.gui")
check("the missing host's path is shown", HOST in r.stdout + r.stderr, r.stdout + r.stderr)

# against the host's own `pack` (the release build, when it is there)
REAL = os.path.join(GUI, "dist", "gui-host")
if not os.path.isfile(REAL):
    print("SKIP comparison with gui-host pack: no " + REAL)
else:
    shutil.copy(REAL, HOST)
    for what, manifest, gui in (("without gui.json", MANIFEST, None), ("with gui.json", with_ficus('{"gui": %s}' % GUIJSON), GUIJSON)):
        write(P + "/elm.json", manifest)
        ficus(P, "src/Main.fic", "--output=mine.gui", "--id=same")
        d = os.path.join(S, "ref-" + ("json" if gui else "plain"))
        write(d + "/index.html", PAGE)
        if gui:
            write(d + "/gui.json", gui)
        r = subprocess.run([HOST, "pack", d + "/index.html", "-o", d + "/ref.gui", "--id", "same"], capture_output=True, text=True, timeout=60)
        check("the same bytes as gui-host pack, " + what,
              r.returncode == 0 and os.path.isfile(P + "/mine.gui") and read(P + "/mine.gui") == read(d + "/ref.gui"), r.stderr)
    write(P + "/elm.json", MANIFEST)


# one app run under headless weston
def run_app():
    test_host = os.path.join(GUI, "build", "gui-host-test")
    if not (os.path.isfile(test_host) and shutil.which("weston") and os.environ.get("XDG_RUNTIME_DIR")):
        print("SKIP run under weston: needs gui-host/build/gui-host-test, weston and XDG_RUNTIME_DIR")
        return
    shutil.copy(test_host, HOST)
    B = os.path.join(S, "browser")
    shutil.copytree(os.path.join(REPO, "ficus-tests", "dom", "browser"), B, ignore=shutil.ignore_patterns("elm-stuff"))
    r = ficus(B, "src/BEBasic.elm", "--output=" + S + "/basic.gui", "--id=app")
    r2 = ficus(B, "src/BEBasic.elm", "--target=wasm")
    check("BEBasic as an app and as a page", r.returncode == 0 and r2.returncode == 0, r.stderr + r2.stderr)
    player = os.path.join(S, "player.js")
    script = json.dumps(json.loads(read(B + "/src/BEBasic.json")))
    write(player, "const FICUS_SCRIPT = " + script + ";\n" + read(os.path.join(GUI, "tests", "player.js")).decode())
    sock = "ficus-guiapp-%d" % os.getpid()
    weston = subprocess.Popen(["weston", "--backend=headless", "--socket=" + sock, "--width=1024", "--height=768", "--idle-time=0"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(100):
            if os.path.exists(os.path.join(os.environ["XDG_RUNTIME_DIR"], sock)):
                break
            time.sleep(0.05)
        results = []
        for n, cmd in (("app", [S + "/basic.gui", "--test", player]),
                       ("page", [test_host, B + "/index.html", "--id", "app", "--test", player])):
            genv = dict(os.environ, WAYLAND_DISPLAY=sock, GDK_BACKEND="wayland", GSK_RENDERER="cairo",
                        XDG_DATA_HOME=S + "/data-" + n, XDG_CACHE_HOME=S + "/cache-" + n)
            genv.pop("DISPLAY", None)
            results.append(subprocess.run(cmd, env=genv, capture_output=True, timeout=60))
        a, p = results
        check("the app runs under headless weston: exit 0, a result equal to the plain page's",
              a.returncode == 0 and p.returncode == 0 and len(a.stdout) > 100 and a.stdout == p.stdout,
              "exit %d/%d, %d/%d bytes %s" % (a.returncode, p.returncode, len(a.stdout), len(p.stdout), a.stderr[-400:]))
    finally:
        weston.terminate()
        weston.wait()


if args.run:
    run_app()

print("guiapp: %d checks, %d failed" % (count, failed))
if not failed:
    shutil.rmtree(S, ignore_errors=True)
else:
    print("guiapp: kept " + S)
sys.exit(1 if failed else 0)
