#!/usr/bin/env python3
"""T5-A6: write the jsc case f32print-<k> as a deep.py project in DIR/src and print its least -K for C."""
import argparse, importlib.util, os, sys
sys.dont_write_bytecode = True
H = os.path.dirname(os.path.abspath(__file__))
def load(name, path):
    s = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(s)
    sys.path.insert(0, os.path.dirname(path)); s.loader.exec_module(m); return m
p = argparse.ArgumentParser(); p.add_argument("--elm", required=True); p.add_argument("--elm-home", required=True); p.add_argument("--work", required=True); p.add_argument("--timeout", type=int, default=300)
a = p.parse_args(); a.elm = os.path.abspath(a.elm)
deep = load("deep", H + "/deep.py"); jsc = load("jscrun", H + "/../../firmiana-tests/jsc/run.py")
src = jsc.case_f32print(1)[0]
d = a.work + "/f32print"
deep.write(d, {})
open(d + "/src/Main.fmn", "w").write(src)
open(d + "/src/Main.elm", "w").write("")
os.remove(d + "/src/Main.elm")
def run(k):
    import shutil, subprocess
    shutil.rmtree(d + "/elm-stuff", ignore_errors=True)
    r = subprocess.run(["timeout", str(a.timeout), a.elm, "make", "src/Main.fmn", "--output=x.c"], cwd=d, env=dict(os.environ, ELM_HOME=a.elm_home, GHCRTS="-K%dk" % k), capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr
for k in (256, 512, 1024, 2048, 4096):
    rc, out = run(k)
    print("f32print-1 c -K%dk rc=%d %s" % (k, rc, "overflow" if "stack overflow" in out else "" if rc == 0 else out[-300:]))
    if rc == 0: break
