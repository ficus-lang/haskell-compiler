#!/usr/bin/env python3
"""COMPAT-3: the DOM of a browser program on JavaScript (elm/virtual-dom's kernel, changed by Ficus.JsDomPatch) and WebAssembly
(runtime/fic_wasm_dom.js), against Elm 0.19.3 under jsdom (ficus-tools/dom/drive.mjs).

guards   #2032 #2060 #2144 #2245: a property the DOM refuses (className of an SVG element, type of a textarea) is set as its
         attribute, an attribute name it refuses ("", "a b") is skipped. Elm throws (checked, as the documented difference);
         Ficus equals Elm's run of a twin program (ref/) that uses the attribute Elm accepts, at every snapshot.
control  setters Elm accepts: Ficus equals Elm at every snapshot.

Legs: Ficus JavaScript dev and --optimize, Ficus WASM (needs WASI_SDK_PATH; else SKIP).

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--only NAME,...]
"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, REPO, Run, project      # noqa: E402

WASM = bool(os.environ.get("WASI_SDK_PATH"))
DRIVE = os.path.join(REPO, "ficus-tools", "dom", "drive.mjs")
BROWSER_JSON = json.load(open(os.path.join(REPO, "ficus-tests", "dom", "browser", "elm.json")))

# name: (kind, script)
CASES = {
    "G2032": ("guard", "guard.json"),
    "G2060": ("guard", "guard.json"),
    "G2144": ("guard", "guard.json"),
    "G2245": ("guard", "guard.json"),
    "GControl": ("control", "guard.json"),
}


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
        err = "\n".join(l for l in r.stderr.splitlines() if not l.startswith("Compiled in "))
        try: snaps = json.loads(r.stdout)["snaps"]
        except (ValueError, KeyError): return None, (err or r.stdout) or "exit %d" % r.returncode
        return snaps, err if r.returncode == 0 else (err or "exit %d" % r.returncode)

    def run(self, tag, compiler, name, srcdir, out, script, *flags):
        d = self.build(tag, compiler, name, srcdir, out, *flags)
        return self.drive(d, out, name, script) if d else (None, "build failed")


def ficus_legs():
    return [("Ficus JavaScript", "f.js", ()), ("Ficus JavaScript --optimize", "o.js", ("--optimize",))] + \
           ([("Ficus WASM", "x.mjs", ("--target=wasm",))] if WASM else [])


def check(x, name):
    kind, script = CASES[name]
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
    for who, out, flags in ficus_legs():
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
    env.pop("FICUS_HOME", None)
    dom = os.path.dirname(DRIVE)
    if not os.path.isdir(os.path.join(dom, "node_modules")):
        subprocess.run(["npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund"], cwd=dom, capture_output=True)
    if not WASM: print("compat3: WASM legs SKIP (WASI_SDK_PATH is not set)")
    t = Run()
    with tempfile.TemporaryDirectory(prefix="compat3-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        x = Ctx(a, t, env, tmp)
        for name in CASES:
            if not a.only or name in a.only.split(","): check(x, name)
    print("compat3: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
