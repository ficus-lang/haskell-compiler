#!/usr/bin/env python3
"""COMPAT-2: eight open items of the compiler issue list (docs/compiler-issues/ISSUES-OTHER.md of the workspace). Each case is
compared with Elm 0.19.3: the result is Elm's, or the documented fix, and then Elm's own wrong result is checked too, so that
the list of differences stays true.

closures  #1813 #2268 #2017 #2221: a function made in a tail call loop captures its own iteration's values on JavaScript, as
          C and WebAssembly already did (Firmiana.JsTailClosure). Legs: JavaScript dev and --optimize, C --rc (ASan/UBSan, 0 live)
          and --no-rc, WASM. A loop without such a function stays Elm's JavaScript byte for byte.
ports     #1450: two ports of one name are refused by C and WASM builds (Elm's JavaScript throws at start); a port that the
          program does not reach does not count.
debug     #2163 #2324: --optimize refuses Debug for every output, /dev/null too.
package   #2256: `main` in a package: a report, and no output file (Elm: an internal error).
script    #2039: `</script>` and `<!--` in a string do not end the script of a JavaScript page (Firmiana.ScriptEscape).
programs  #2357: several programs in one JavaScript file: each has its own ports (Firmiana.Ports).
links     #2149: a link with target="_self" goes to onUrlRequest (Firmiana.JsLinkPatch, runtime/fmn_wasm_shim.js).
chars     #2366: a Char literal that is half of a surrogate pair is written as \\uXXXX (Generate.JavaScript.CharLiteral), where Elm
          writes three bytes that are not UTF-8; the rest of the file, and every other Char literal, is Elm's byte for byte.

The WASM legs need WASI_SDK_PATH and wasmtime; without them they are reported as SKIP.

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--only closures,ports,...]
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "src")
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, ELM_JSON, REPO, RT, SAN, WARN, Run, node, project      # noqa: E402

WASM = bool(os.environ.get("WASI_SDK_PATH"))
DOM = os.path.join(REPO, "firmiana-tools", "dom")
NOISE = ("FMN_STATS", "FMN_DROP_ALL", "Compiled in DEV mode", "Compiled in DEBUG mode")
BROWSER_JSON = json.load(open(os.path.join(REPO, "firmiana-tests", "dom", "browser", "elm.json")))


def src(*names):
    return [os.path.join(SRC, n) for n in names]


class Ctx:
    def __init__(self, a, t, env, tmp): self.a, self.t, self.env, self.tmp = a, t, env, tmp

    def dir(self, name, files, manifest=ELM_JSON):
        d = os.path.join(self.tmp, name)
        project(d, files, manifest)
        return d

    def make(self, compiler, d, *args):
        shutil.rmtree(os.path.join(d, "elm-stuff"), ignore_errors=True)
        p = subprocess.run(CAP + [compiler, "make", *args], cwd=d, env=self.env, capture_output=True, text=True)
        return p.returncode, p.stdout + p.stderr

    def built(self, tag, compiler, d, *args):
        rc, text = self.make(compiler, d, *args)
        if rc: self.t.fail("%s: build: %s" % (tag, text[-1500:]))
        return rc == 0

    def run(self, d, cmd):
        return subprocess.run(CAP + cmd, cwd=d, env=self.env, capture_output=True, text=True)

    def equal(self, tag, got, want):
        if got == want: self.t.good(tag)
        else: self.t.fail("%s:\n--- got\n%s\n--- want\n%s" % (tag, str(got)[-1200:], str(want)[-1200:]))

    def true(self, tag, ok, detail=""):
        if ok: self.t.good(tag)
        else: self.t.fail("%s: %s" % (tag, str(detail)[-900:]))

    def same_bytes(self, tag, d, entries, out, *flags):
        """the Firmiana build equals Elm 0.19.3's, byte for byte"""
        got = []
        for compiler, name in ((self.a.ref, "ref-" + out), (self.a.elm, "new-" + out)):
            if not self.built(tag, compiler, d, *entries, "--output=" + name, *flags): return
            got.append(open(os.path.join(d, name), "rb").read())
        self.true(tag, got[0] == got[1], "differs from Elm: %d and %d bytes" % (len(got[0]), len(got[1])))

    def cc(self, tag, d, c, exe, extra=()):
        p = subprocess.run(CAP + ["gcc", "-O2", "-ffp-contract=off", "-w", *extra, "-I", RT, c, "-o", exe, "-lm", "-pthread"],
                           cwd=d, env=self.env, capture_output=True, text=True)
        if p.returncode: self.t.fail("%s: gcc: %s" % (tag, p.stderr[-900:]))
        return p.returncode == 0

    def wasm(self, d, w):
        return self.run(d, [os.environ.get("WASMTIME", "wasmtime"), "run", w])


def logged(r):
    """the strings that `Debug.log "r"` printed"""
    return "".join(l + "\n" for l in re.findall(r'^r: "(.*)"$', r.stdout + r.stderr, re.M))


def r_lines(r):
    return [l for l in (r.stdout + r.stderr).splitlines() if l.startswith("r: ")]


def closures(x):
    want = open(os.path.join(HERE, "expected", "Closures.out")).read()
    d = x.dir("closures", src("Cases.elm", "Closures.elm", "ClosuresPort.elm", "Unchanged.elm"))
    if x.built("closures js", x.a.elm, d, "src/Closures.elm", "--output=x.js"):
        r = node(d, "x.js", "Closures", x.env)
        x.equal("closures: JavaScript", logged(r) if not r.returncode else r.stderr[-900:], want)
    open(os.path.join(d, "port.js"), "w").write(
        "const app = require(process.argv[2]).Elm.ClosuresPort.init();\n"
        "app.ports.out.subscribe((s) => console.log(s));\napp.ports.go.send(null);\n")
    for flags in ([], ["--optimize"]):
        tag = "closures: JavaScript, ports%s" % "".join(" " + f for f in flags)
        if x.built(tag, x.a.elm, d, "src/ClosuresPort.elm", "--output=p.js", *flags):
            r = x.run(d, ["node", "port.js", "./p.js"])
            got = "".join(l + "\n" for l in r.stdout.splitlines() if not l.startswith(NOISE))
            x.equal(tag, got if not r.returncode else r.stderr[-900:], want)
    for mode, extra in (("--rc", SAN), ("--no-rc", [])):
        tag = "closures: C %s" % mode
        if x.built(tag, x.a.elm, d, "src/Closures.elm", "--output=x%s.c" % mode, mode) and x.cc(tag, d, "x%s.c" % mode, "./x" + mode, extra):
            r = x.run(d, ["./x" + mode])
            live = not extra or any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines())
            x.equal(tag, (logged(r), live) if not r.returncode else r.stderr[-900:], (want, True))
    if WASM and x.built("closures: WASM", x.a.elm, d, "src/Closures.elm", "--output=x.wasm", "--target=wasm"):
        x.equal("closures: WASM", logged(x.wasm(d, "x.wasm")), want)
    # Elm 0.19.3 gets this program wrong (a continuation that refers to itself)
    if x.built("closures: Elm", x.a.ref, d, "src/Closures.elm", "--output=e.js"):
        r = node(d, "e.js", "Closures", x.env)
        x.true("closures: Elm 0.19.3 overflows the stack here (documented difference)", r.returncode and "RangeError" in r.stderr, r.stderr[-400:])
    x.same_bytes("closures: loops without such a function: Elm's JavaScript", d, ["src/Unchanged.elm"], "u.js")
    # the four programs of the issues: what Elm prints, and what Firmiana prints
    for name, elm, right in (("Issue1813", "r: [0,0,0]", "r: [1,2,3]"), ("Issue2268", "r: [3,3,3]", "r: [3,2,1]"),
                             ("Issue2017", "RangeError", "r: True"), ("Issue2221", "RangeError", "r: 720")):
        d = x.dir(name, [os.path.join(SRC, "issues", name + ".elm")])
        for compiler, who, want_ in ((x.a.ref, "Elm 0.19.3", elm), (x.a.elm, "Firmiana", right)):
            tag = "%s %s: %s" % (name, who, want_)
            if x.built(tag, compiler, d, "src/%s.elm" % name, "--output=x.js"):
                r = node(d, "x.js", name, x.env)
                x.true(tag, want_ in r.stdout + r.stderr, (r.stdout + r.stderr)[-300:])


def ports(x):
    d = x.dir("dup", src("dup/Main.elm", "dup/Other.elm"))
    x.same_bytes("ports: duplicate name, JavaScript is Elm's", d, ["src/Main.elm"], "x.js")
    r = x.run(d, ["node", "-e", "require('./new-x.js').Elm.Main.init()"])
    x.true("ports: duplicate name, JavaScript throws at start as Elm", r.returncode and "only be one port named" in r.stderr, r.stderr[-300:])
    outs = [("x.c", ["--rc"]), ("y.c", ["--no-rc"]), ("x", [])] + ([("x.wasm", ["--target=wasm"])] if WASM else [])
    for out, flags in outs:
        rc, text = x.make(x.a.elm, d, "src/Main.elm", "--output=" + out, *flags)
        x.true("ports: duplicate name refused, %s %s" % (out, " ".join(flags)),
               rc and "DUPLICATE PORT NAME" in text and "`income`" in text and "Main and Other" in text and not os.path.exists(os.path.join(d, out)), text)
    d = x.dir("unreached", src("unreached/Main.elm", "unreached/Other.elm"))
    if x.built("ports: unreached, Elm", x.a.ref, d, "src/Main.elm", "--output=e.js"):
        want = r_lines(node(d, "e.js", "Main", x.env))
        for mode in ("--rc", "--no-rc"):
            tag = "ports: a port not reached is no clash, C %s" % mode
            if x.built(tag, x.a.elm, d, "src/Main.elm", "--output=x.c", mode) and x.cc(tag, d, "x.c", "./x"):
                x.equal(tag, r_lines(x.run(d, ["./x"])), want)
        if WASM and x.built("ports: unreached, WASM", x.a.elm, d, "src/Main.elm", "--output=x.wasm", "--target=wasm"):
            x.equal("ports: a port not reached is no clash, WASM", r_lines(x.wasm(d, "x.wasm")), want)


def debug(x):
    d = x.dir("debug", src("DebugUse.elm", "NoDebug.elm", "Derived.fmn"))
    outs = [("/dev/null", []), ("x.js", []), ("x.html", []), ("x.c", ["--rc"]), ("y.c", ["--no-rc"]), ("x", [])]
    outs += [("x.wasm", ["--target=wasm"]), ("w.html", ["--target=wasm"])] if WASM else []
    for out, flags in outs:
        tag = "%s %s" % (out, " ".join(flags))
        rc, text = x.make(x.a.elm, d, "src/DebugUse.elm", "--optimize", "--output=" + out, *flags)
        x.true("debug: refused with --optimize, " + tag,
               rc and "DEBUG REMNANTS" in text and (out == "/dev/null" or not os.path.exists(os.path.join(d, out))), text)
        rc, text = x.make(x.a.elm, d, "src/NoDebug.elm", "--optimize", "--output=" + out, *flags)
        x.true("debug: without Debug --optimize builds, " + tag, rc == 0, text)
    x.built("debug", x.a.elm, d, "src/DebugUse.elm", "--output=z.c") and x.t.good("debug: without --optimize Debug builds")
    x.built("debug derived", x.a.elm, d, "src/Derived.fmn", "--optimize", "--output=d.c") and x.t.good("debug: a derived toString is no Debug use")
    rc, text = x.make(x.a.ref, d, "src/DebugUse.elm", "--optimize", "--output=e.js")
    x.true("debug: Elm 0.19.3 refuses the .js too", rc and "DEBUG REMNANTS" in text, text)
    rc, text = x.make(x.a.ref, d, "src/DebugUse.elm", "--optimize", "--output=/dev/null")
    x.true("debug: Elm 0.19.3 accepts /dev/null (documented difference)", rc == 0, text)
    if WASM:
        # the Browser module that Firmiana adds to a WASM build has a Debug.todo of its own
        d = x.dir("debug-browser", src("Links.elm"), BROWSER_JSON)
        x.built("debug browser", x.a.elm, d, "src/Links.elm", "--optimize", "--target=wasm", "--output=b.html") \
            and x.t.good("debug: a Browser.application builds with --optimize to WASM")


def package(x):
    manifest = {"type": "package", "name": "a/b", "summary": "s", "license": "BSD-3-Clause", "version": "1.0.0",
                "exposed-modules": ["NoDebug"], "elm-version": "0.19.0 <= v < 0.20.0",
                "dependencies": {"elm/core": "1.0.0 <= v < 2.0.0"}, "test-dependencies": {}}
    d = x.dir("package", src("NoDebug.elm", "Shared.elm"), manifest)
    outs = [("x.js", []), ("x.html", []), ("x.c", []), ("x", [])] + ([("x.wasm", ["--target=wasm"])] if WASM else [])
    for out, flags in outs:
        rc, text = x.make(x.a.elm, d, "src/NoDebug.elm", "--output=" + out, *flags)
        x.true("package: main refused, " + out, rc and "MAIN IN A PACKAGE" in text and not os.path.exists(os.path.join(d, out)), text)
    rc, text = x.make(x.a.elm, d, "src/NoDebug.elm")
    x.true("package: main refused without --output", rc and "MAIN IN A PACKAGE" in text, text)
    rc, text = x.make(x.a.elm, d, "src/NoDebug.elm", "--output=/dev/null")
    x.true("package: --output=/dev/null still checks the module", rc == 0, text)
    rc, text = x.make(x.a.ref, d, "src/NoDebug.elm", "--output=e.js")
    x.true("package: Elm 0.19.3 fails with an internal error (documented difference)", rc and "elm/kernel" in text, text)


PAGE_JS = """
const { JSDOM, VirtualConsole } = require(process.argv[2]);
const alerts = [];
const dom = new JSDOM(require("fs").readFileSync(process.argv[3], "utf8"), {
  runScripts: "dangerously", pretendToBeVisual: true, virtualConsole: new VirtualConsole(),
  beforeParse(w) { w.alert = (x) => alerts.push(x); } });
setTimeout(() => {
  const ps = Array.from(dom.window.document.querySelectorAll("div > p"), (p) => p.textContent);
  console.log(JSON.stringify({ ps, alerts: alerts.length }));
  dom.window.close();
}, 100);
"""


def script(x):
    d = x.dir("script", src("Script.elm", "NoDebug.elm"), BROWSER_JSON)
    open(os.path.join(d, "page.js"), "w").write(PAGE_JS)
    want = {"ps": ["</script><script>alert(1)</script>", "<!--<script> </SCRIPT > <\\/script> a<b"], "alerts": 0}
    for flags in ([], ["--optimize"]):
        tag = "script: JavaScript page%s" % "".join(" " + f for f in flags)
        if x.built(tag, x.a.elm, d, "src/Script.elm", "--output=a.html", *flags):
            html = open(os.path.join(d, "a.html")).read()
            x.true(tag + ": one </script, no <!--", html.lower().count("</script") == 1 and "<!--" not in html, html.lower().count("</script"))
            r = x.run(d, ["node", "page.js", os.path.join(DOM, "node_modules", "jsdom"), "a.html"])
            x.equal(tag + ": shows the strings", json.loads(r.stdout) if r.returncode == 0 and r.stdout else r.stderr[-600:], want)
    if x.built("script: Elm", x.a.ref, d, "src/Script.elm", "--output=e.html"):
        r = x.run(d, ["node", "page.js", os.path.join(DOM, "node_modules", "jsdom"), "e.html"])
        got = json.loads(r.stdout) if r.returncode == 0 and r.stdout else {}
        x.true("script: Elm 0.19.3's page does not show them (documented difference)", got != want, got)
    x.same_bytes("script: .js output is Elm's", d, ["src/Script.elm"], "s.js")
    x.same_bytes("script: a page without such strings is Elm's", d, ["src/NoDebug.elm"], "n.html")


PORTS_JS = """
const { Elm } = require(process.argv[2]);
const got = [];
const apps = {};
for (const name of ["A", "B", "Plain"]) {
  apps[name] = Elm[name].init();
  console.log(name, apps[name].ports ? Object.keys(apps[name].ports).sort().join(",") : "-");
}
for (const name of ["A", "B"]) {
  const p = apps[name].ports;
  p[name.toLowerCase() + "Out"].subscribe((s) => got.push(s));
}
apps.A.ports.aIn.send("one");
apps.B.ports.bIn.send("two");
setTimeout(() => console.log(got.sort().join("; ")), 20);
"""


def programs(x):
    d = x.dir("programs", src("A.elm", "B.elm", "Shared.elm", "Plain.elm", "NoDebug.elm"))
    open(os.path.join(d, "ports.js"), "w").write(PORTS_JS)
    every = "aIn,aOut,bIn,bOut,shared"
    mine = ["A aIn,aOut,shared", "B bIn,bOut,shared", "Plain -", "A got one; B got two"]
    elms = ["A " + every, "B " + every, "Plain " + every, "A got one; B got two"]
    for flags in ([], ["--optimize"]):
        for compiler, who, want in ((x.a.elm, "Firmiana", mine), (x.a.ref, "Elm 0.19.3 (documented difference)", elms)):
            tag = "programs: %s%s" % (who, "".join(" " + f for f in flags))
            if x.built(tag, compiler, d, "src/A.elm", "src/B.elm", "src/Plain.elm", "--output=m.js", *flags):
                r = x.run(d, ["node", "ports.js", "./m.js"])
                got = [l for l in r.stdout.splitlines() if not l.startswith(NOISE)]
                x.equal(tag, got if not r.returncode else r.stderr[-900:], want)
    x.same_bytes("programs: one program with ports is Elm's", d, ["src/A.elm"], "a.js")
    x.same_bytes("programs: several without ports are Elm's", d, ["src/Plain.elm", "src/NoDebug.elm"], "n.js")


def links(x):
    d = x.dir("links", src("Links.elm"), BROWSER_JSON)
    drive = os.path.join(DOM, "drive.mjs")
    legs = [(x.a.ref, "Elm 0.19.3 (documented difference)", "e.js", "/a"), (x.a.elm, "Firmiana JavaScript", "f.js", "/a /b /c")]
    legs += [(x.a.elm, "Firmiana WASM", "x.mjs", "/a /b /c")] if WASM else []
    for compiler, who, out, want in legs:
        tag = "links: %s: onUrlRequest gets %s" % (who, want)
        flags = ["--target=wasm"] if out.endswith(".mjs") else []
        if not x.built(tag, compiler, d, "src/Links.elm", "--optimize", "--output=" + out, *flags): continue
        cmd = ["wasm", out, "x.wasm"] if flags else ["elm", out, "Links"]
        r = x.run(d, ["node", drive, *cmd, os.path.join(SRC, "Links.json")])
        try: got = re.findall(r"<p>(.*?)</p>", json.loads(r.stdout)["snaps"][-1][1])[-1]
        except (ValueError, KeyError, IndexError): got = (r.stdout + r.stderr)[-900:]
        x.equal(tag, got, want)


CHARS_JS = """
const app = Object.values(require(process.argv[2]).Elm)[0].init();
app.ports.out.subscribe((s) => console.log(s));
app.ports.go.send(null);
"""


def chars(x):
    d = x.dir("chars", src("Surrogates.elm", "CharLiterals.elm"))
    open(os.path.join(d, "chars.js"), "w").write(CHARS_JS)
    right = ["56320 NaN 57343 55295 57344", "low low high other other", "ab"]
    for flags in ([], ["--optimize"]):
        mode, texts = "".join(" " + f for f in flags), []
        for compiler, who in ((x.a.ref, "Elm 0.19.3 (documented difference)"), (x.a.elm, "Firmiana")):
            tag = "chars: surrogates, %s%s" % (who, mode)
            if not x.built(tag, compiler, d, "src/Surrogates.elm", "--output=s.js", *flags): return
            texts.append(open(os.path.join(d, "s.js"), "rb").read())
            r = x.run(d, ["node", "chars.js", "./s.js"])
            got = [l for l in r.stdout.splitlines() if not l.startswith(NOISE)]
            if compiler == x.a.elm: x.equal(tag, got if not r.returncode else r.stderr[-900:], right)
            else: x.true(tag + ": reads U+FFFD", not r.returncode and got[:1] == ["65533 65533 65533 55295 57344"], got or r.stderr[-900:])
        escaped, n = re.subn(rb"\xed[\xa0-\xbf][\x80-\xbf]", lambda m: b"\\u%04x" % ord(m.group().decode("utf-8", "surrogatepass")), texts[0])
        x.true("chars: the surrogates are the only difference from Elm's file%s" % mode, n == 7 and escaped == texts[1], "%d surrogates" % n)
        x.same_bytes("chars: U+2028, U+2029 and the other characters are Elm's%s" % mode, d, ["src/CharLiterals.elm"], "c.js", *flags)
        r = x.run(d, ["node", "chars.js", "./new-c.js"])
        x.equal("chars: they are read as written%s" % mode, [l for l in r.stdout.splitlines() if not l.startswith(NOISE)], ["1 2 3 4 5 6 7 8" + " 9" * 9])


ALL = [closures, ports, debug, package, script, programs, links, chars]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(REPO, "..", "bin", "elm0193")); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm, a.ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    env.pop("FIRMIANA_HOME", None)
    if not os.path.isdir(os.path.join(DOM, "node_modules")):
        subprocess.run(["npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund"], cwd=DOM, capture_output=True)
    if not WASM: print("compat2: WASM legs SKIP (WASI_SDK_PATH is not set)")
    t = Run()
    with tempfile.TemporaryDirectory(prefix="compat2-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        for case in ALL:
            if not a.only or case.__name__ in a.only.split(","): case(Ctx(a, t, env, tmp))
    print("compat2: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
