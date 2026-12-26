#!/usr/bin/env python3
"""COMPAT-3: the DOM of a browser program on JavaScript (elm/virtual-dom's kernel, changed by Firmiana.JsDomPatch) and WebAssembly
(runtime/fmn_wasm_dom.js), against Elm 0.19.3 under jsdom (firmiana-tools/dom/drive.mjs).

guards   #2032 #2060 #2144 #2245: a property the DOM refuses (className of an SVG element, type of a textarea) is set as its
         attribute, an attribute name it refuses ("", "a b") is skipped. Elm throws (checked, as the documented difference);
         Firmiana equals Elm's run of a twin program (ref/) that uses the attribute Elm accepts, at every snapshot.
control  setters Elm accepts: Firmiana equals Elm at every snapshot.
outside  DOM changes made outside the program, as browser extensions make them (drive.mjs "mutate": a translator's <font>
         elements, a password manager's elements in a form, an element removed, moved to another list of the program, wrapped,
         one put between two items, text of a keyed item), then patches there (outside/NAME.json: "breaking" changes, which
         Elm does not survive, and "safe" ones, which it does: a foreign element after the root's own children). The oracle is
         Elm with the safe changes only; Elm with all of them throws or differs (checked, the documented difference); Firmiana
         with all of them equals the oracle at every snapshot from the first event on (and the events' outputs), and Firmiana
         without any change equals Elm at every snapshot.

Legs: Firmiana JavaScript dev and --optimize (outside: with --dom-recover=on, which JavaScript needs), Firmiana WASM (recovery on by
default; needs WASI_SDK_PATH; else SKIP).
switch   --dom-recover: JavaScript off by default, WASM on by default (bench/bench.py measured the cost).

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--only NAME,...]
"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, REPO, Run, project      # noqa: E402

WASM = bool(os.environ.get("WASI_SDK_PATH"))
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
BROWSER_JSON = json.load(open(os.path.join(REPO, "firmiana-tests", "dom", "browser", "elm.json")))

# name: (kind, script)
CASES = {
    "G2032": ("guard", "guard.json"),
    "G2060": ("guard", "guard.json"),
    "G2144": ("guard", "guard.json"),
    "G2245": ("guard", "guard.json"),
    "GControl": ("control", "guard.json"),
}
for _n in ["OTranslate", "ORemove", "OInsert", "OMiddle", "OWrap", "OMove", "OKeyed", "ORoot", "ODocument"]:
    CASES[_n] = ("outside", os.path.join("outside", _n + ".json"))


class Ctx:
    def __init__(self, a, t, env, tmp): self.a, self.t, self.env, self.tmp = a, t, env, tmp

    def build(self, tag, compiler, name, srcdir, out, *flags):
        d = os.path.join(self.tmp, "%s-%s-%s" % (name, os.path.basename(srcdir), out.replace(".", "_")))
        shutil.rmtree(d, ignore_errors=True)
        project(d, [os.path.join(srcdir, name + ".elm")], BROWSER_JSON)
        p = subprocess.run(CAP + [compiler, "make", "src/%s.elm" % name, "--output=" + out, *flags], cwd=d, env=self.env,
                           capture_output=True, text=True)
        if p.returncode:
            self.t.fail("%s: build: %s" % (tag, (p.stdout + p.stderr)[-1500:]))
            return None
        return d

    # (snapshots, error text): the error is drive's failure or anything the program printed on stderr
    def drive(self, d, out, name, script):
        cmd = ["wasm", out, "x.wasm"] if out.endswith(".mjs") else ["elm", out, name]
        r = subprocess.run(CAP + ["node", DRIVE, *cmd, os.path.join(HERE, script)], cwd=d, env=self.env, capture_output=True, text=True)
        self.last = r.stdout
        err = "\n".join(l for l in r.stderr.splitlines() if not l.startswith("Compiled in "))
        try: snaps = json.loads(r.stdout)["snaps"]
        except (ValueError, KeyError): return None, (err or r.stdout) or "exit %d" % r.returncode
        return snaps, err if r.returncode == 0 else (err or "exit %d" % r.returncode)

    def run(self, tag, compiler, name, srcdir, out, script, *flags):
        d = self.build(tag, compiler, name, srcdir, out, *flags)
        return self.drive(d, out, name, script) if d else (None, "build failed")


def firmiana_legs(recover=()):
    return [("Firmiana JavaScript", "f.js", recover), ("Firmiana JavaScript --optimize", "o.js", ("--optimize",) + recover)] + \
           ([("Firmiana WASM", "x.mjs", ("--target=wasm",))] if WASM else [])


# the switch: JavaScript without --dom-recover keeps Elm's patching (no recovery code), --dom-recover=on has it; WASM has it unless
# --dom-recover=off
def switch(x):
    src = os.path.join(HERE, "src")
    for tag, out, flags, needle, want in [
            ("JavaScript without --dom-recover has no recovery", "f.js", (), "_VirtualDom_fmnKids", False),
            ("JavaScript --dom-recover=on has the recovery", "f.js", ("--dom-recover=on",), "_VirtualDom_fmnKids", True)] + ([
            ("WASM has the recovery", "x.mjs", ("--target=wasm",), "const FMN_DOM_RECOVER = true;", True),
            ("WASM --dom-recover=off has not", "x.mjs", ("--target=wasm", "--dom-recover=off"), "const FMN_DOM_RECOVER = false;", True)] if WASM else []):
        d = x.build("switch: " + tag, x.a.elm, "OTranslate", src, out, *flags)
        if d is None: continue
        has = needle in open(os.path.join(d, out), encoding="utf-8").read()
        (x.t.good if has == want else x.t.fail)("switch: " + tag)


# the snapshots and event outputs from time t on
def after(snaps, outs, t):
    return [s for s in snaps if s[0] > t], [o for o in outs if o[0] >= t and o[1] == "event"]


def outside(x, name, script):
    spec = json.load(open(os.path.join(HERE, script)))
    t0 = min(e[0] for e in spec["events"])
    variants = {}
    for v, muts in [("none", []), ("safe", spec.get("safe", [])), ("all", spec.get("safe", []) + spec.get("breaking", []))]:
        path = os.path.join(x.tmp, "%s-%s.json" % (name, v))
        json.dump(dict({k: spec[k] for k in ("until", "events")}, mutate=muts), open(path, "w"))
        variants[v] = path
    src = os.path.join(HERE, "src")

    def run(compiler, out, v, *flags):
        d = x.build("%s %s" % (name, out), compiler, name, src, out, *flags)
        if not d: return None, None, "build failed"
        snaps, err = x.drive(d, out, name, variants[v])
        try: outs = json.loads(x.last)["outs"]
        except (ValueError, KeyError): outs = None
        return snaps, outs, err

    plain, _, err = run(x.a.ref, "e.js", "none")
    if plain is None or err: return x.t.fail("%s: Elm 0.19.3 without changes: %s" % (name, err[:900]))
    want_s, want_o, err = run(x.a.ref, "e.js", "safe")
    if want_s is None or err: return x.t.fail("%s: Elm 0.19.3 with the safe changes: %s" % (name, err[:900]))
    want = after(want_s, want_o, t0)
    if spec.get("breaking"):
        got_s, got_o, err = run(x.a.ref, "e.js", "all")
        broken = bool(err) or got_s is None or after(got_s, got_o or [], t0) != want
        tag = "%s: Elm 0.19.3 does not survive the outside changes (documented difference)" % name
        (x.t.good if broken else x.t.fail)(tag + ("" if broken else ": it did"))
    for who, out, flags in firmiana_legs(("--dom-recover=on",)):
        tag = "%s: %s with the outside changes equals Elm's oracle" % (name, who)
        got_s, got_o, err = run(x.a.elm, out, "all", *flags)
        got = after(got_s, got_o, t0) if got_s is not None and got_o is not None else None
        if got == want and not err: x.t.good(tag)
        else: x.t.fail("%s:\n  got  %s\n  want %s\n  err  %s" % (tag, got, want, err[:900]))
        tag = "%s: %s without changes equals Elm" % (name, who)
        got_s, _, err = run(x.a.elm, out, "none", *flags)
        if got_s == plain and not err: x.t.good(tag)
        else: x.t.fail("%s:\n  got  %s\n  want %s\n  err  %s" % (tag, got_s, plain, err[:900]))


def check(x, name):
    kind, script = CASES[name]
    if kind == "outside": return outside(x, name, script)
    src, ref = os.path.join(HERE, "src"), os.path.join(HERE, "ref")
    if kind == "guard":
        snaps, err = x.run(name, x.a.ref, name, src, "e.js", script)
        tag = "%s: Elm 0.19.3 throws (documented difference)" % name
        (x.t.good if err and ("TypeError" in err or "DOMException" in err) else x.t.fail)(tag + ("" if err else ": it did not"))
        want, err = x.run(name, x.a.ref, name, ref, "e.js", script)
        if want is None or err: return x.t.fail("%s: Elm 0.19.3 on the twin program: %s" % (name, err[:900]))
    else:
        want, err = x.run(name, x.a.ref, name, src, "e.js", script)
        if want is None or err: return x.t.fail("%s: Elm 0.19.3: %s" % (name, err[:900]))
    for who, out, flags in firmiana_legs():
        tag = "%s: %s equals Elm%s" % (name, who, "'s twin" if kind == "guard" else "")
        got, err = x.run(tag, x.a.elm, name, src, out, script, *flags)
        if got == want and not err: x.t.good(tag)
        else: x.t.fail("%s:\n  got  %s\n  want %s\n  err  %s" % (tag, got, want, err[:900]))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(REPO, "..", "bin", "elm0193")); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm, a.ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    env.pop("FIRMIANA_HOME", None)
    dom = os.path.dirname(DRIVE)
    if not os.path.isdir(os.path.join(dom, "node_modules")):
        subprocess.run(["npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund"], cwd=dom, capture_output=True)
    if not WASM: print("compat3: WASM legs SKIP (WASI_SDK_PATH is not set)")
    t = Run()
    with tempfile.TemporaryDirectory(prefix="compat3-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        x = Ctx(a, t, env, tmp)
        for name in CASES:
            if not a.only or name in a.only.split(","): check(x, name)
        if not a.only or "switch" in a.only.split(","): switch(x)
    print("compat3: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
