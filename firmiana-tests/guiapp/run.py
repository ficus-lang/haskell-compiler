#!/usr/bin/env python3
"""GUI-R1: `fmn make --output=NAME.gui` (terminal/src/GuiApp.hs), checked byte for byte against gui-host/docs/PAYLOAD.md.

  run.py --elm BIN [--elm-home DIR] [--run]      (needs WASI_SDK_PATH)

BIN is copied to a scratch prefix as bin/fmn, with share/firmiana/gui-host beside it: a made-up host for the payload checks,
so that they need no GUI build. When ../gui-host/dist/gui-host exists, the app is also compared with what that host's own
`pack` writes. --run (not in the gate) packs the test host of ../gui-host/build with a Browser program, runs the app under
headless weston with gui-host's player, and compares its result with the same host on the plain page.

R4b: the service names of gui.json against share/firmiana/gui-host-services.txt, and a native .gui (the default since GUI-R4f; --target=wasm for the WASM app) with a stub gui-native
directory (needs gcc): the compile and link lines, the native page handed to the program's own `pack`, and the errors.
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
FIRMIANA = os.path.join(S, "prefix", "bin", "fmn")
HOST = os.path.join(S, "prefix", "share", "firmiana", "gui-host")
os.makedirs(os.path.dirname(FIRMIANA))
shutil.copy(os.path.abspath(args.elm), FIRMIANA)
os.chmod(FIRMIANA, 0o755)
FAKE = b"\x7fELF made-up host\x00" + bytes(range(256)) * 300
write(HOST, FAKE, 0o755)

home = args.elm_home
if not home:
    home = os.path.join(S, "home")
    shutil.copytree(os.path.join(W, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
elif os.path.basename(home.rstrip("/")) == "0.19.3":
    home = os.path.dirname(home.rstrip("/"))
env = dict(os.environ, FIRMIANA_HOME=home, ELM_HOME=home, TMPDIR=S)


def firmiana(cwd, *a, umask=None, default=False):
    # GUI-R4f: a .gui is native by default; the checks of the WASM app say --target=wasm unless default=True
    a = list(a)
    if not default and any(x.endswith(".gui") for x in a) and not any(x.startswith("--target") for x in a):
        a.append("--target=wasm")
    return subprocess.run([FIRMIANA, "make"] + a, cwd=cwd, env=env, capture_output=True, text=True, timeout=600,
                          preexec_fn=(lambda: os.umask(umask)) if umask is not None else None)


def payload(path):
    """PAYLOAD.md read independently; returns (host, page, gui.json, id) or raises AssertionError"""
    data = read(path)
    assert len(data) >= 64, "too short"
    t = data[-64:]
    page_off, page_len, json_off, json_len, id_off, id_len, version, reserved = struct.unpack("<6Q2I", t[:56])
    assert t[56:] == b"FIRMIGUI", "magic %r" % t[56:]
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


def refused(name, cwd, title, out, *a, default=False, shown=()):
    if out and os.path.exists(os.path.join(cwd, out)):
        os.remove(os.path.join(cwd, out))
    r = firmiana(cwd, *a, default=default)
    text = r.stdout + r.stderr
    check(name, r.returncode != 0 and title in text and all(w in text for w in shown) and not (out and os.path.isfile(os.path.join(cwd, out))), text)


# the project: `fmn init`'s browser program
P = os.path.join(S, "proj")
os.makedirs(P)
r = subprocess.run([FIRMIANA, "init"], cwd=P, env=env, input="y\n", capture_output=True, text=True, timeout=600)
check("fmn init", r.returncode == 0, r.stdout + r.stderr)
MANIFEST = read(os.path.join(P, "elm.json")).decode()
r = firmiana(P, "src/Main.fmn")
check("the default index.html", r.returncode == 0 and os.path.isfile(P + "/index.html"), r.stdout + r.stderr)
PAGE = read(P + "/index.html")

r = firmiana(P, "src/Main.fmn", "--output=My_App é.gui", umask=0o077)
check("make --output=NAME.gui", r.returncode == 0 and "My_App é.gui" in r.stdout + r.stderr, r.stdout + r.stderr)
app("payload: host, the default page, no gui.json, id from the output name, mode 0755 under umask 077",
    P + "/My_App é.gui", FAKE, PAGE, b"", b"my-app")
firmiana(P, "src/Main.fmn", "--output=out/deep/x.gui", "--id=--Hello,  World!!")
app("--id, sanitized; the output directory is made", P + "/out/deep/x.gui", FAKE, PAGE, b"", b"hello-world")
firmiana(P, "src/Main.fmn", "--output=x.gui", "--id=" + "a" * 62 + " bcd")
app("id: cut at 63 characters, then the trailing - dropped", P + "/x.gui", FAKE, PAGE, b"", b"a" * 62)
r = firmiana(P, "src/Main.fmn", "--output=x.gui", "--target=wasm")
check("--target=wasm", r.returncode == 0, r.stdout + r.stderr)
app("--target=wasm: the same app, replaced in place", P + "/x.gui", FAKE, PAGE, b"", b"x")
r = firmiana(P + "/src", "Main.fmn", "--output=sub.gui")
app("from a subdirectory of the project", P + "/src/sub.gui", FAKE, PAGE, b"", b"sub")
check("no temporary files left", not [f for d in (P, P + "/src", P + "/out/deep") for f in os.listdir(d) if ".tmp" in f])

# gui.json: the raw bytes of "firmiana"."gui"
GUIJSON = ('{ "ports" :{\n      "askOpen": {"service": "dialog.open", "reply": "opened"},\n'
           '      "readFile": {"reply": "fileRead", "service": "file.read", "extra": [1, "}"]}\n    }, "later": null }')


def with_firmiana(value):
    end = MANIFEST.rstrip()
    assert end.endswith("}")
    return end[:-1].rstrip() + ',\n    "firmiana": ' + value + "\n}\n"


write(P + "/elm.json", with_firmiana('{ "other": "x", "gui": ' + GUIJSON + " }"))
r = firmiana(P, "src/Main.fmn", "--output=j.gui")
app("gui.json from elm.json, byte for byte", P + "/j.gui", FAKE, PAGE, GUIJSON.encode(), b"j")
os.rename(P + "/elm.json", P + "/firmiana.json")
r = firmiana(P, "src/Main.fmn", "--output=k.gui")
app("gui.json from firmiana.json", P + "/k.gui", FAKE, PAGE, GUIJSON.encode(), b"k")
os.rename(P + "/firmiana.json", P + "/elm.json")
write(P + "/elm.json", with_firmiana('{ "c-ffi": {} }'))
firmiana(P, "src/Main.fmn", "--output=n.gui")
app('"firmiana" without "gui": no gui.json', P + "/n.gui", FAKE, PAGE, b"", b"n")
for what, value in (("a string", '"ports"'), ("a port without reply", '{"ports": {"a": {"service": "dialog.open"}}}'),
                    ("ports a list", '{"ports": []}')):
    write(P + "/elm.json", with_firmiana('{ "gui": ' + value + " }"))
    refused("bad gui.json (%s) refused" % what, P, "BAD GUI SETTINGS", "bad.gui", "src/Main.fmn", "--output=bad.gui")
write(P + "/elm.json", MANIFEST)

# a host that already carries a payload is cut at page_off
shutil.copy(P + "/j.gui", HOST)
firmiana(P, "src/Main.fmn", "--output=again.gui")
app("a packed app as the host: only its host part is copied", P + "/again.gui", FAKE, PAGE, b"", b"again")
write(HOST, FAKE, 0o755)

# refusals
refused("an output name without a usable id", P, "NO APP ID", "___.gui", "src/Main.fmn", "--output=___.gui")
refused("--id without a usable character", P, "NO APP ID", "r.gui", "src/Main.fmn", "--output=r.gui", "--id=é!")
refused("--target=native without share/firmiana/gui-native", P, "NO NATIVE GUI LIBRARY", "r.gui",
        "src/Main.fmn", "--output=r.gui", "--target=native")
refused("GUI-R4f: the default is native: without share/firmiana/gui-native the error names --target=wasm", P,
        "NO NATIVE GUI LIBRARY", "r.gui", "src/Main.fmn", "--output=r.gui", default=True, shown=("--target=wasm",))
refused("--debug", P, "DEBUG WITH A GUI APP", "r.gui", "src/Main.fmn", "--output=r.gui", "--debug")
refused("--id with another output", P, "ID WITHOUT A GUI APP", "r.html", "src/Main.fmn", "--output=r.html", "--id=x")
refused("no entry file", P, "GUI APP ENTRY", "r.gui", "--output=r.gui")
shutil.copy(os.path.join(REPO, "firmiana-tests", "webhtml", "src", "Hello.fmn"), P + "/src/Hello.fmn")
refused("a Cli.program", P, "COMMAND LINE PROGRAM AS A GUI APP", "r.gui", "src/Hello.fmn", "--output=r.gui")
os.makedirs(P + "/d.gui")
refused("the output is a directory", P, "OUTPUT IS A DIRECTORY", None, "src/Main.fmn", "--output=d.gui")
os.remove(HOST)
refused("no share/firmiana/gui-host", P, "NO GUI HOST", "r.gui", "src/Main.fmn", "--output=r.gui")
r = firmiana(P, "src/Main.fmn", "--output=r.gui")
check("the missing host's path is shown", HOST in r.stdout + r.stderr, r.stdout + r.stderr)

# gui.json's service names, against the list the host installs (without the list: the shape only, as above)
SERVICES = os.path.join(S, "prefix", "share", "firmiana", "gui-host-services.txt")
write(HOST, FAKE, 0o755)
write(P + "/elm.json", with_firmiana('{ "gui": ' + GUIJSON + " }"))
write(SERVICES, "dialog.open\nfile.read\n\n")
r = firmiana(P, "src/Main.fmn", "--output=s.gui")
app("services: every name in the host's list", P + "/s.gui", FAKE, PAGE, GUIJSON.encode(), b"s")
write(SERVICES, "dialog.open\nfile.readText\n")
refused("services: a name that is not in the list", P, "UNKNOWN GUI SERVICE", "u.gui", "src/Main.fmn", "--output=u.gui")
r = firmiana(P, "src/Main.fmn", "--output=u.gui")
text = r.stdout + r.stderr
check("services: the port, the name and the list's path are shown",
      all(w in text for w in ('"readFile"', '"file.read"', SERVICES, "file.readText")), text)
write(P + "/elm.json", MANIFEST)
os.remove(SERVICES)
os.remove(HOST)



# GUI-R3c: "allow" in the "gui" settings, and the services that the program reaches (Firmiana.Mono.GuiAllow)
HEAD = """module Main exposing (main)

import Browser
import Firmiana.Host as Host
import Firmiana.Host.Dialog as Dialog
import Firmiana.Host.File as File
import Html exposing (Html, div, text)
import Task


main : Program () String String
main =
    Browser.element { init = \\_ -> ( "", start ), update = \\msg _ -> ( msg, Cmd.none ), view = \\m -> div [] [ text m ], subscriptions = \\_ -> Sub.none }

"""
PROGRAMS = {
    # the wrappers called, and File.read passed as a value
    "wrappers": HEAD + """
start : Cmd String
start =
    Dialog.open { title = "Open" }
        |> Task.andThen (\\p -> Task.succeed (Maybe.withDefault "" p))
        |> Task.andThen File.read
        |> Task.attempt (\\r -> Result.withDefault "err" r)
""",
    # a wrapper kept in a value, then used
    "value": HEAD + """
reader : String -> Task.Task Host.Error String
reader =
    File.read


start : Cmd String
start =
    reader "/x" |> Task.attempt (\\r -> Result.withDefault "err" r)
""",
    # Firmiana.Host.call itself, with a literal
    "direct": HEAD + """
start : Cmd String
start =
    Host.call "file.write" "{}" |> Task.attempt (\\r -> Result.withDefault "err" r)
""",
    # a name that is computed: a helper's parameter
    "computed": HEAD + """
ask : String -> Cmd String
ask service =
    Host.call service "" |> Task.attempt (\\r -> Result.withDefault "err" r)


start : Cmd String
start =
    Cmd.batch [ ask "dialog.save", Dialog.open { title = "T" } |> Task.attempt (\\_ -> "") ]
""",
    # a literal that is no service
    "unknown": HEAD + """
start : Cmd String
start =
    Host.call "dialog.openn" "" |> Task.attempt (\\r -> Result.withDefault "err" r)
""",
    # the wrappers are imported and not used; an unused definition calls a service
    "unused": HEAD + """
neverUsed : Task.Task Host.Error (Maybe String)
neverUsed =
    Dialog.save { title = "S", name = "n" }


start : Cmd String
start =
    Cmd.none
""",
    # the call is in another module of the project (a dependency of main)
    "dependency": HEAD.replace("import Task\n", "import Task\nimport Util\n") + """
start : Cmd String
start =
    Util.pick
""",
}
UTIL = """module Util exposing (pick)

import Firmiana.Host.Dialog as Dialog
import Task


pick : Cmd String
pick =
    Dialog.save { title = "Save", name = "x.txt" } |> Task.attempt (\\_ -> "")
"""


ORIG_MAIN = read(P + "/src/Main.fmn")


def allow_case(name, program, value, ok, shown=(), notshown=(), out="al.gui", manifest="elm.json"):
    write(P + "/src/Main.fmn", PROGRAMS[program])
    write(P + "/src/Util.fmn", UTIL)
    if manifest == "firmiana.json":
        os.remove(P + "/elm.json")
        write(P + "/firmiana.json", with_firmiana('{ "gui": ' + value + " }"))
    else:
        write(P + "/elm.json", MANIFEST if value is None else with_firmiana('{ "gui": ' + value + " }"))
    if os.path.exists(P + "/" + out):
        os.remove(P + "/" + out)
    r = firmiana(P, "src/Main.fmn", "--output=" + out)
    text = r.stdout + r.stderr
    good = (r.returncode == 0 and os.path.isfile(P + "/" + out)) if ok else (r.returncode != 0 and not os.path.isfile(P + "/" + out))
    good = good and all(w in text for w in shown) and not any(w in text for w in notshown)
    check("allow: " + name, good, text)
    if os.path.exists(P + "/firmiana.json"):
        os.remove(P + "/firmiana.json")
        write(P + "/elm.json", MANIFEST)
    return r


write(HOST, FAKE, 0o755)
BOTH = '{ "allow": ["dialog.open", "file.read"] }'
allow_case("wrappers, nothing allowed", "wrappers", None, False, ("GUI SERVICE NOT ALLOWED", "Main.start", '"dialog.open"', '"file.read"', "elm.json"),
           notshown=("Firmiana.Host.Dialog.open calls",))
allow_case("wrappers, one of two allowed", "wrappers", '{ "allow": ["dialog.open"] }', False, ('"file.read"', '["dialog.open", "file.read"]'),
           notshown=('calls the host service "dialog.open"',))
allow_case("wrappers, both allowed", "wrappers", BOTH, True)
check("allow: the list reaches gui.json byte for byte", payload(P + "/al.gui")[2] == BOTH.encode(), payload(P + "/al.gui")[2])
allow_case("allow in firmiana.json", "wrappers", BOTH, True, manifest="firmiana.json")
check("allow: firmiana.json, the list reaches gui.json", payload(P + "/al.gui")[2] == BOTH.encode(), payload(P + "/al.gui")[2])
allow_case("a wrapper passed as a value, nothing allowed", "value", '{ "allow": [] }', False, ('"file.read"', "Main.reader"))
allow_case("a wrapper passed as a value, allowed", "value", '{ "allow": ["file.read"] }', True)
allow_case("a direct call, not allowed", "direct", '{ "ports": {} }', False, ('Main.start calls the host service "file.write"',))
allow_case("a direct call, allowed", "direct", '{ "allow": ["file.write"] }', True)
allow_case("a computed name: a note, the build goes on", "computed", '{ "allow": ["dialog.open"] }', True, ("Main.ask", "not a literal"))
allow_case("a computed name does not hide a literal that is missing", "computed", '{ "allow": [] }', False, ('"dialog.open"', "GUI SERVICE NOT ALLOWED", "Main.ask"))
allow_case("a literal that is no service", "unknown", '{ "allow": ["dialog.open"] }', False, ('"dialog.openn"', "no such service", "dialog.save"))
allow_case("an unused call is no error", "unused", '{ "allow": [] }', True, notshown=("NOT ALLOWED",))
allow_case("an unused call, no gui settings at all", "unused", None, True)
allow_case("a call in another module of the project", "dependency", '{ "allow": [] }', False, ('Util.pick calls the host service "dialog.save"',))
allow_case("a call in another module, allowed", "dependency", '{ "allow": ["dialog.save"] }', True)
allow_case('"ports" and "allow" are independent', "wrappers",
           '{ "allow": ["dialog.open", "file.read"], "ports": { "p": { "service": "dialog.save", "reply": "r" } } }', True)
allow_case('"ports" alone does not allow a Task call', "wrappers", '{ "ports": { "p": { "service": "dialog.open", "reply": "r" } } }', False,
           ("GUI SERVICE NOT ALLOWED",))
for what, value in (("a string", '"dialog.open"'), ("an object", '{"dialog.open": true}'), ("a number in the list", '["dialog.open", 3]'), ("null", "null")):
    allow_case("wrong shape: allow is " + what, "wrappers", '{ "allow": ' + value + " }", False, ("BAD GUI SETTINGS",))
allow_case("an unknown service in allow", "wrappers", '{ "allow": ["file.read", "file.delete"] }', False, ("UNKNOWN GUI SERVICE", '"file.delete"', "dialog.save"))
allow_case("a wrong shape stops the build also when nothing is called", "unused", '{ "allow": 5 }', False, ("BAD GUI SETTINGS",))
# builds that are not .gui are not looked at
for out in ("al.html", "al.c"):     # (a build to JavaScript sees elm/json only as a direct dependency, as for any module)
    write(P + "/src/Main.fmn", PROGRAMS["wrappers"])
    write(P + "/src/Util.fmn", UTIL)
    write(P + "/elm.json", with_firmiana('{ "gui": { "allow": ["file.delete"] } }'))
    r = firmiana(P, "src/Main.fmn", "--output=" + out, *(["--target=wasm"] if out.endswith(".html") else []))
    check("allow: not a .gui build (" + out + "): not looked at", r.returncode == 0 and "ALLOW" not in (r.stdout + r.stderr).upper(), r.stdout + r.stderr)
write(P + "/elm.json", MANIFEST)
write(P + "/src/Main.fmn", ORIG_MAIN)
os.remove(P + "/src/Util.fmn")
os.remove(HOST)

# the wrappers need elm/json; a module of the project with the same name wins
W2 = os.path.join(S, "nojson")
write(W2 + "/elm.json", json.dumps({"type": "package", "name": "me/lib", "summary": "x", "license": "BSD-3-Clause", "version": "1.0.0",
      "exposed-modules": ["Main"], "elm-version": "0.19.0 <= v < 0.20.0", "dependencies": {"elm/core": "1.0.0 <= v < 2.0.0"},
      "test-dependencies": {}}, indent=4))
# (an application always lists elm/json, for its flags and ports: the case is a package)
write(W2 + "/src/Main.fmn", "module Main exposing (go)\n\nimport Firmiana.Host.Dialog as Dialog\nimport Task\n\n\n"
      "go : Task.Task x ()\ngo =\n    Task.onError (\\_ -> Task.succeed ()) (Task.map (\\_ -> ()) (Dialog.open { title = \"x\" }))\n")
for out in ("w.c", "w.js"):
    r = firmiana(W2, "src/Main.fmn", "--output=" + out)
    t = r.stdout + r.stderr
    check("wrappers: without elm/json the import error says why (" + out + ")",
          r.returncode != 0 and "MODULE NOT FOUND" in t and "Firmiana.Host.Dialog" in t and "elm/json" in t, t)
write(W2 + "/src/Firmiana/Host/Dialog.fmn", "module Firmiana.Host.Dialog exposing (open)\n\nimport Task\n\n\nopen : { title : String } -> Task.Task String (Maybe String)\nopen r =\n    Task.succeed (Just (\"own \" ++ r.title))\n")
for out in ("w.c",):     # (generating nothing: the package has no main; the modules are compiled)
    r = firmiana(W2, "src/Main.fmn", "--output=/dev/null")
    check("wrappers: without elm/json a project's own module of that name is used (" + out + ")",
          r.returncode == 0 and "Compiled 2 modules" in r.stdout + r.stderr, r.stdout + r.stderr)

# R4b: a native app, linked with a stub gui-native directory (its path has a space). The stub library's main takes the
# program's fmn_rx_* functions, and its `pack` writes "id NUL gui.json-or-- NUL page" instead of a payload
STUB_MAIN = r"""
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include "fmn_host.h"
void *stub_program[] = { (void *)fmn_rx_start, (void *)fmn_rx_tick, (void *)fmn_rx_continue, (void *)fmn_rx_ready,
  (void *)fmn_rx_dom_kind, (void *)fmn_rx_ports, (void *)fmn_rx_send, (void *)fmn_rx_event_decode, (void *)fmn_rx_event_misses,
  (void *)fmn_rx_event_send, (void *)fmn_rx_event_drop, (void *)fmn_rx_event_release, (void *)fmn_rx_global_event,
  (void *)fmn_rx_dom_more, (void *)fmn_rx_dom_done, (void *)fmn_rx_raf, (void *)fmn_rx_frame, (void *)fmn_rx_url_change,
  (void *)fmn_rx_url_request, (void *)fmn_rx_complete, (void *)fmn_rx_stop, (void *)fmn_rx_error_code, (void *)fmn_rx_error,
  (void *)fmn_rx_set_now };
static void copy(const char *path, FILE *o) {
  FILE *f = fopen(path, "rb"); int c;
  if (f == NULL) { fputc('-', o); return; }
  while ((c = getc(f)) != EOF) putc(c, o);
  fclose(f);
}
int main(int argc, char **argv) {
  char json[4096]; FILE *o; char *slash;
  if (argc != 7 || strcmp(argv[1], "pack") || strcmp(argv[3], "-o") || strcmp(argv[5], "--id")) return 64;
  if (!strcmp(argv[6], "fail")) { fputs("stub: told to fail\n", stderr); return 74; }
  o = fopen(argv[4], "wb");
  if (o == NULL) return 73;
  fputs(argv[6], o); fputc(0, o);
  strcpy(json, argv[2]); slash = strrchr(json, '/'); strcpy(slash + 1, "gui.json");
  copy(json, o); fputc(0, o); copy(argv[2], o);
  fclose(o);
  return chmod(argv[4], 0755) ? 74 : 0;
}
"""
if not shutil.which("gcc"):
    print("SKIP native app: no gcc")
else:
    NPRE = os.path.join(S, "native prefix")
    NFIRMIANA = os.path.join(NPRE, "bin", "fmn")
    NDIR = os.path.join(NPRE, "share", "firmiana", "gui-native")
    os.makedirs(os.path.dirname(NFIRMIANA))
    os.makedirs(NDIR)
    shutil.copy(FIRMIANA, NFIRMIANA)
    shutil.copy(os.path.join(REPO, "runtime", "fmn_host.h"), NDIR)
    write(S + "/stub.c", STUB_MAIN)
    write(S + "/extra.c", "int stub_extra = 1;\n")
    built = [subprocess.run(c, capture_output=True, text=True) for c in (
        ["gcc", "-std=c99", "-fPIE", "-D_DEFAULT_SOURCE", "-I" + NDIR, "-c", S + "/stub.c", "-o", S + "/stub.o"],   # GUI-R4h: -pie
        ["ar", "rcs", NDIR + "/libfmngui.a", S + "/stub.o"],
        ["gcc", "-fPIE", "-c", S + "/extra.c", "-o", S + "/extra.o"],
        ["ar", "rcs", NDIR + "/libstubextra.a", S + "/extra.o"])]
    check("the stub library", all(r.returncode == 0 for r in built), [r.stderr for r in built])
    LINK = "{dir}/libfmngui.a -L{dir} -lstubextra -lm\n"
    write(NDIR + "/link.txt", LINK)
    CCLOG = S + "/cc.log"
    write(S + "/ccwrap", '#!/usr/bin/env python3\nimport json, os, sys\nopen(%r, "a").write(json.dumps(sys.argv[1:]) + "\\n")\n'
          'os.execvp("gcc", ["gcc"] + sys.argv[1:])\n' % CCLOG, 0o755)

    def native(*a, sdk=False):
        nenv = dict(env) if sdk else dict(env, WASI_SDK_PATH=S + "/no-sdk")
        return subprocess.run([NFIRMIANA, "make", "src/Main.fmn"] + list(a), cwd=P, env=nenv,
                              capture_output=True, text=True, timeout=600)

    def parts(path):
        try:
            return read(path).split(b"\0", 2)
        except OSError:
            return [b"", b"", b""]

    write(P + "/shim.c", "int guiapp_shim(void) { return 1; }\n")
    write(P + "/elm.json", with_firmiana('{ "gui": %s, "c-ffi": { "sources": ["shim.c"], "ldflags": ["-Wl,--as-needed"] } }' % GUIJSON))
    r = native("--output=nat/My App.gui", "--cc=" + S + "/ccwrap")
    OUT = P + "/nat/My App.gui"
    check("native: make --output=NAME.gui is native by default (GUI-R4f), without a wasi-sdk",
          r.returncode == 0 and os.path.isfile(OUT) and "My App.gui" in r.stdout and "gui-host: packed" not in r.stdout + r.stderr,
          r.stdout + r.stderr)
    ident, gui, page = (parts(OUT) + [b"", b""])[:3]
    check("native: packed by the program's own pack: the id and gui.json", ident == b"my-app" and gui == GUIJSON.encode(), (ident, gui[:200]))
    check("native: the native page (IPC transport, no .wasm)",
          page.startswith(b"<!DOCTYPE HTML>") and b"firmianaChannel" in page and b"fmnWasmText" not in page and b"WebAssembly" not in page,
          page[:300])
    check("native: init gets onTrace = window.__firmianaTrace (GUI-R5d); the WASM page does not",
          b"onTrace: window.__firmianaTrace" in page and b"__firmianaTrace" not in PAGE, page[-400:])
    check("native: the intermediate program is removed, no temporary files",
          not os.path.exists(P + "/elm-stuff/firmiana-gui/app") and not [f for f in os.listdir(P + "/nat") if ".tmp" in f])
    calls = [json.loads(l) for l in read(CCLOG).decode().splitlines()] if os.path.exists(CCLOG) else []
    compiles = [c for c in calls if "-c" in c and ("-I" + NDIR) in c]
    probes = [c for c in calls if any(x.endswith("firmiana-harden.c") for x in c)]      # GUI-R4h: NativeHarden asks the compiler
    links = [c for c in calls if "-c" not in c and "-o" in c and c not in probes]
    check("native: the program is compiled with -I gui-native", len(compiles) == 1 and "-ffp-contract=off" in compiles[0], calls)
    # GUI-R4h: hardened (gcc takes every flag; FORTIFY 2 unless the compiler defines its own), on the unit, the shim and the link
    HARD_C = ["-fPIE", "-fstack-protector-strong", "-fstack-clash-protection"]
    HARD_LD = ["-pie", "-Wl,-z,relro,-z,now"]
    own_fortify = "_FORTIFY_SOURCE" in subprocess.run(["gcc", "-O2", "-dM", "-E", "-"], input="", capture_output=True, text=True).stdout
    fort = [] if own_fortify else ["-U_FORTIFY_SOURCE", "-D_FORTIFY_SOURCE=2"]
    shims = [c for c in calls if "-c" in c and any(x.endswith("shim.c") for x in c)]
    hard = lambda c: all(f in c for f in HARD_C + fort)
    check("native: hardened (GUI-R4h): the unit and the shim with %s, the link with %s" % (" ".join(HARD_C + fort), " ".join(HARD_LD)),
          len(compiles) == 1 and hard(compiles[0]) and len(shims) == 1 and hard(shims[0]) and len(links) == 1
          and links[0][-len(HARD_LD):] == HARD_LD, calls)
    ok = False
    if len(links) == 1:
        link = links[0][:-len(HARD_LD)] if links[0][-len(HARD_LD):] == HARD_LD else links[0]
        tail = [NDIR + "/libfmngui.a", "-L" + NDIR, "-lstubextra", "-lm", "-Wl,--as-needed"]
        ok = (link[0] == "-o" and link[-len(tail):] == tail and len(link) == len(tail) + 4
              and link[2].endswith(".rx.o") and link[3].endswith("shim.o"))
    check("native: link = objects, link.txt's words with {dir} replaced, then the FFI's (then GUI-R4h's)", ok, links)
    write(P + "/elm.json", MANIFEST)
    os.remove(P + "/shim.c")
    r = native("--output=nat/My App.gui", "--id=other", "--target=native")
    check("native: built again over the app (--target=native); no gui.json left from the build before",
          r.returncode == 0 and parts(OUT)[:2] == [b"other", b"-"], r.stdout + r.stderr + str(parts(OUT)[:2]))

    def nrefused(name, title, shown, *a, also=()):
        out = P + "/nr.gui"
        if os.path.exists(out):
            os.remove(out)
        r = native("--output=nr.gui", *a)
        text = r.stdout + r.stderr
        check(name, r.returncode != 0 and title in text and shown in text and all(w in text for w in also) and not os.path.exists(out)
              and not [f for f in os.listdir(P) if f.startswith("nr.gui")], text)

    nrefused("native: no C compiler; the error names --target=wasm (GUI-R4f)", "NO C COMPILER", "no-such-cc", "--cc=no-such-cc",
             also=("--target=wasm", "nr.gui"))
    nrefused("native: --target=wasm builds the WASM app (here: no share/firmiana/gui-host in this prefix)", "NO GUI HOST", "gui-host",
             "--target=wasm")
    nrefused("native: pack fails", "PACKING THE APP FAILED", "stub: told to fail", "--id=fail")
    write(NDIR + "/link.txt", "{dir}/libfmngui.a -lno-such-library\n")
    nrefused("native: the link fails", "NATIVE GUI LINK FAILED", "-lno-such-library")
    write(NDIR + "/link.txt", LINK)
    for missing in ("libfmngui.a", "fmn_host.h", "link.txt"):
        os.rename(NDIR + "/" + missing, NDIR + "/away")
        nrefused("native: no " + missing, "NO NATIVE GUI LIBRARY", NDIR + "/" + missing)
        os.rename(NDIR + "/away", NDIR + "/" + missing)

# against the host's own `pack` (the release build, when it is there)
REAL = os.path.join(GUI, "dist", "gui-host")
if not os.path.isfile(REAL):
    print("SKIP comparison with gui-host pack: no " + REAL)
else:
    shutil.copy(REAL, HOST)
    for what, manifest, gui in (("without gui.json", MANIFEST, None), ("with gui.json", with_firmiana('{"gui": %s}' % GUIJSON), GUIJSON)):
        write(P + "/elm.json", manifest)
        firmiana(P, "src/Main.fmn", "--output=mine.gui", "--id=same")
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
    shutil.copytree(os.path.join(REPO, "firmiana-tests", "dom", "browser"), B, ignore=shutil.ignore_patterns("elm-stuff"))
    r = firmiana(B, "src/BEBasic.elm", "--output=" + S + "/basic.gui", "--id=app")
    r2 = firmiana(B, "src/BEBasic.elm", "--target=wasm")
    check("BEBasic as an app and as a page", r.returncode == 0 and r2.returncode == 0, r.stderr + r2.stderr)
    player = os.path.join(S, "player.js")
    script = json.dumps(json.loads(read(B + "/src/BEBasic.json")))
    write(player, "const FIRMIANA_SCRIPT = " + script + ";\n" + read(os.path.join(GUI, "tests", "player.js")).decode())
    sock = "firmiana-guiapp-%d" % os.getpid()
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
