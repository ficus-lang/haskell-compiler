#!/usr/bin/env python3
"""ERR-7: the compiler's messages for seven open elm/compiler issues (docs/compiler-issues/ISSUES-OTHER.md, "bad error message").
Each cases/<id>/ has cmd.sh (run in an empty directory with ELM, the compiler, and elm.json already there) and expected.txt, its
output byte for byte, the directory written as <tmp>.   Usage: run.py --elm BIN [--elm-home DIR] [--only ID,..] [--update]
"""
import argparse, difflib, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
APP = ('{"type":"application","source-directories":["src"],"elm-version":"0.19.3",'
       '"dependencies":{"direct":{"elm/core":"1.0.5","elm/json":"1.1.3"},"indirect":{}},'
       '"test-dependencies":{"direct":{},"indirect":{}}}\n')

ap = argparse.ArgumentParser()
ap.add_argument("--elm", required=True)
ap.add_argument("--elm-home")
ap.add_argument("--only")
ap.add_argument("--update", action="store_true")
a = ap.parse_args()

env = dict(os.environ, ELM=os.path.abspath(a.elm), LC_ALL="C.UTF-8")
if a.elm_home:
    env["ELM_HOME"] = os.path.abspath(a.elm_home)
    env.pop("FIRMIANA_HOME", None)
ids = sorted(os.listdir(os.path.join(HERE, "cases")))
if a.only:
    ids = [i for i in ids if i in a.only.split(",")]
bad = 0
for cid in ids:
    case = os.path.join(HERE, "cases", cid)
    work = os.path.realpath(tempfile.mkdtemp(prefix="err7."))
    try:
        os.mkdir(os.path.join(work, "src"))
        open(os.path.join(work, "elm.json"), "w").write(APP)
        p = subprocess.run(["sh", os.path.join(case, "cmd.sh")], cwd=work, env=env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180)
        got = p.stdout.decode("utf-8", "backslashreplace").replace(work, "<tmp>")
    finally:
        subprocess.run(["chmod", "-R", "u+w", work])
        shutil.rmtree(work, ignore_errors=True)
    exp = os.path.join(case, "expected.txt")
    if a.update:
        open(exp, "w").write(got)
    want = open(exp).read() if os.path.exists(exp) else ""
    if got == want:
        print("ok   " + cid)
    else:
        bad += 1
        print("FAIL " + cid)
        sys.stdout.writelines(difflib.unified_diff(want.splitlines(True), got.splitlines(True), "expected", "got"))
print("err7: %d cases, %d differ" % (len(ids), bad))
sys.exit(1 if bad else 0)
