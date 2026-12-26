#!/usr/bin/env python3
"""FLUSH: every build prints its last line. Compiles a two module project to /dev/null again and again from no elm-stuff and
expects exit status 0 and "Success! Compiled 2 modules." each time (ThreadSafe.Progress.track waits for its printer thread).
run.py --elm COMPILER [--elm-home HOME] [--runs N]"""
import argparse, os, shutil, subprocess, sys, tempfile

ELM_JSON = """{"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
  "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
  "test-dependencies": {"direct": {}, "indirect": {}}}
"""
SOURCES = {"Helper.fmn": "module Helper exposing (one)\n\n\none : Int\none =\n    1\n",
           "Main.fmn": "module Main exposing (two)\n\nimport Helper\n\n\ntwo : Int\ntwo =\n    Helper.one + 1\n"}
WANT = "Success! Compiled 2 modules."

ap = argparse.ArgumentParser()
ap.add_argument("--elm", required=True)
ap.add_argument("--elm-home")
ap.add_argument("--runs", type=int, default=200)
a = ap.parse_args()

env = dict(os.environ)
env.pop("FIRMIANA_HOME", None)
if a.elm_home:
    env["ELM_HOME"] = env["FIRMIANA_HOME"] = os.path.abspath(a.elm_home)
failed = 0
with tempfile.TemporaryDirectory(prefix="successflush.") as d:
    os.mkdir(os.path.join(d, "src"))
    for name, text in [("elm.json", ELM_JSON)] + [("src/" + n, s) for n, s in SOURCES.items()]:
        with open(os.path.join(d, name), "w", encoding="utf-8") as f:
            f.write(text)
    for i in range(a.runs):
        shutil.rmtree(os.path.join(d, "elm-stuff"), ignore_errors=True)
        p = subprocess.run([os.path.abspath(a.elm), "make", "src/Main.fmn", "--output=/dev/null"], cwd=d, env=env,
                           capture_output=True, text=True, timeout=120)
        if p.returncode != 0 or WANT not in p.stdout:
            failed += 1
            if failed <= 3:
                print("FAIL run %d: exit %d: %r" % (i, p.returncode, (p.stdout + p.stderr)[-300:]))
print("successflush: %d compiles, %d failures" % (a.runs, failed))
sys.exit(1 if failed else 0)
