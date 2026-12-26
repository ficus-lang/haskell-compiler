#!/usr/bin/env python3
"""linux_objects.py -- WIN-C: a change of the runtime for Windows must not change what Linux runs.

  linux_objects.py --ref COMPILER --elm COMPILER --elm-home DIR

Builds the acceptance suite and programs that use FileSystem, the zone, the loop, C shims, host threads, the workers and Cli with both
compilers to C, --rc and --no-rc, and compares the -O2 objects of gcc and clang byte for byte (the C text may differ)."""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
RUNALL = os.path.join(TESTS, "runall")
sys.dont_write_bytecode = True
sys.path[:0] = [os.path.join(TESTS, "io"), os.path.join(TESTS, "attach")]
import run as io  # noqa: E402

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "600"]
IO = ["iod-bytes", "iod-dirs", "iod-errors", "iod-metadata", "iob-clock", "ioc-lines", "ioc-worker", "ioh-prompt"]
FFI = ["ffi-int", "ffi-task-ok", "ffie2-async-thread", "ffit1c3-worker-send"]
MT = [("t1a", "T1aMany"), ("t1a", "T1aWithin"), ("t1c3", "T1c3Work")]


def sh(cmd, **kw):
    p = subprocess.run(CAP + cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)
    if p.returncode != 0: sys.exit("failed: %s\n%s" % (" ".join(cmd), p.stdout.decode("utf-8", "replace")[-2000:]))


def main():
    ap = argparse.ArgumentParser()
    for f in ("--ref", "--elm", "--elm-home"): ap.add_argument(f, required=True)
    a = ap.parse_args()
    work = tempfile.mkdtemp(prefix="linux-objects.")
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    env.pop("FIRMIANA_HOME", None)
    progs = [(t["name"], RUNALL, t["fmn"]) for t in json.load(open(os.path.join(RUNALL, "suite.json")))["tests"]]
    for base, names in ((os.path.join(TESTS, "io", "cases"), IO), (os.path.join(TESTS, "ffi", "cases"), FFI), (os.path.join(HERE, "cases"), ["win-zone"])):
        for n in names:
            src, proj = os.path.join(base, n), os.path.join(work, "p_" + n)
            spec = json.load(open(src + "/case.json")) if os.path.exists(src + "/case.json") else {}
            io.setup(src, proj, deps=spec.get("deps", ()))
            ej = json.load(open(proj + "/elm.json"))
            for d in ej["dependencies"]["direct"]: ej["dependencies"]["indirect"].pop(d, None)
            json.dump(ej, open(proj + "/elm.json", "w"))
            progs.append((n, proj, io.main_file(proj)))
    proj = os.path.join(work, "p_mt")
    os.makedirs(proj)
    shutil.copy(os.path.join(TESTS, "t1a", "elm.json"), proj)
    for d in ("t1a", "t1c2", "t1c3"): shutil.copytree(os.path.join(TESTS, d, "src"), proj + "/src", dirs_exist_ok=True)
    progs += [(n, proj, "src/%s.fmn" % n) for _, n in MT]
    same = total = 0
    for name, cwd, src in progs:
        for mode in ("--rc", "--no-rc"):
            objs = []
            for side, elm in (("ref", a.ref), ("new", a.elm)):
                c = os.path.join(work, side, "x.c")
                os.makedirs(os.path.dirname(c), exist_ok=True)
                sh([os.path.join(TESTS, "fmn"), os.path.join(cwd, src), "-o", c], env=dict(env, FIRMIANA_ELM=os.path.abspath(elm), FIRMIANA_FLAGS=mode + " +RTS -M6g -RTS"))
                for cc in ("gcc", "clang"):      # one name in both folders: the object holds it
                    sh([cc, "-std=c99", "-ffp-contract=off", "-O2", "-w", "-I" + os.path.join(os.path.dirname(TESTS), "runtime"), "-c", "x.c", "-o", "x.%s.o" % cc], cwd=os.path.dirname(c))
                    objs.append(open(os.path.join(work, side, "x.%s.o" % cc), "rb").read())
            for k, cc in enumerate(("gcc", "clang")):
                total += 1
                same += objs[k] == objs[k + 2]
                if objs[k] != objs[k + 2]: print("DIFFERENT %s %s %s" % (name, mode, cc), flush=True)
    shutil.rmtree(work, ignore_errors=True)
    print("linux objects: %d of %d identical" % (same, total))
    return 0 if same == total else 1


if __name__ == "__main__":
    sys.exit(main())
