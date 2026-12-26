#!/usr/bin/env python3
"""JS-c3 port harness (docs/JS-VECTOR-DESIGN.md section 5): Vector port encoders and decoders on the JavaScript backend.

  python3 firmiana-tests/jsvec-ports/run.py --elm BIN [--elm-home DIR] [--keep]

Builds Main.fmn to JavaScript (dev mode: the driver renders decode errors from Elm's Error values) and runs drive.js over cases.json:
the outputs of `init`, then each case's input sent to its port, compared with the expected value (deep equality including the typed
array constructor) or the expected error (`<path>: <message>`; a `twin` List port must give the same error). The cases are data, so
a WASM driver can run the same file. Last line: jsvec-ports: N cases, M failed
"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
WORKSPACE = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", help="an ELM_HOME to use as is (default: a fresh copy of elm-home-difftest/0.19.3)")
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    tmp = tempfile.mkdtemp(prefix="jsvec-ports-", dir=os.environ.get("TMPDIR"))
    home = a.elm_home
    if not home:
        home = os.path.join(tmp, "home")
        shutil.copytree(os.path.join(WORKSPACE, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
    d = os.path.join(tmp, "p")
    os.makedirs(os.path.join(d, "src"))
    shutil.copy(os.path.join(HERE, "Main.fmn"), os.path.join(d, "src", "Main.fmn"))
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
               "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
               "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    p = subprocess.run([os.path.abspath(a.elm), "make", "src/Main.fmn", "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode != 0:
        print((p.stdout + p.stderr)[-1500:])
        print("jsvec-ports: build refused, kept: " + tmp)
        sys.exit(1)
    r = subprocess.run(["node", os.path.join(HERE, "drive.js"), "x.js", os.path.join(HERE, "cases.json")], cwd=d,
                       capture_output=True, text=True, timeout=300)
    out = "\n".join(l for l in (r.stdout + r.stderr).splitlines() if "DEV mode" not in l)
    print(out)
    ok = r.returncode == 0 and out.strip().endswith(" 0 failed")
    if not ok:
        print("kept: " + tmp)
    elif not a.keep:
        shutil.rmtree(tmp, ignore_errors=True)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
