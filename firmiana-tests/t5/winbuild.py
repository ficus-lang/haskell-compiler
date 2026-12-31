#!/usr/bin/env python3
"""winbuild.py --compiler FIRMIANA --work DIR [--mingw CLANG] [--zlib DIR] [--level -O1] [--from STEP]
WIN-D: the self-hosted compiler as a Windows program, WORK/windows/fmn.exe (docs/notes/WIN-D.md), from what e1build.py left in WORK.

  c      the translated sources of WORK/project with firmiana-tools/t5/windows in place of some modules, compiled by FIRMIANA to C
  clang  that C, firmiana-tools/t5/kernel/*.c and zlib with llvm-mingw, static
MINGW: default tools/llvm-mingw-20261202 beside the worktree. ZLIB: a directory with zlib's sources; default: those in the package
zlib-0.7.0.0 of Cabal's download cache, unpacked into WORK. Every step runs as e1build.py's."""
import argparse, glob, os, shutil, subprocess, sys, tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1build
import kernels

LIBS = ["-lwinpthread", "-lws2_32", "-lshell32", "-lole32", "-luuid", "-lwinhttp", "-lshlwapi"]
PARENT = os.path.dirname(e1build.ROOT)
# UTF-8 as the process code page (for what the C runtime does with names), long paths, and no request for more rights
MANIFEST = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
<trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges><requestedExecutionLevel level="asInvoker" uiAccess="false"/></requestedPrivileges></security></trustInfo>
<application xmlns="urn:schemas-microsoft-com:asm.v3"><windowsSettings>
<activeCodePage xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>
<longPathAware xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
</windowsSettings></application></assembly>
"""


def zlib_sources(work):
    d = os.path.join(work, "zlib")
    if not os.path.isdir(d):
        found = glob.glob(os.path.expanduser("~/.cabal/packages/*/zlib/0.7.0.0/zlib-0.7.0.0.tar.gz"))
        if not found: sys.exit("winbuild: no zlib-0.7.0.0.tar.gz in ~/.cabal/packages: give --zlib DIR")
        os.makedirs(d)
        with tarfile.open(found[0]) as t:
            for m in t.getmembers():
                if m.isfile() and os.path.dirname(m.name) == "zlib-0.7.0.0/cbits":
                    open(os.path.join(d, os.path.basename(m.name)), "wb").write(t.extractfile(m).read())
    return d


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--work", required=True)
    ap.add_argument("--mingw", default=os.path.join(PARENT, "tools", "llvm-mingw-20261202", "bin", "x86_64-w64-mingw32-clang"))
    ap.add_argument("--zlib"); ap.add_argument("--level", default="-O1")
    ap.add_argument("--from", dest="start", default="c", choices=["c", "clang"])
    a = ap.parse_args()
    work = os.path.abspath(a.work); d = os.path.join(work, "windows"); compiler = os.path.abspath(a.compiler)

    def step(name, cmd, env):
        log = os.path.join(work, name + ".log")
        rc, cpu, mb, wall = e1build.timed(cmd, d, env, log, 7200)
        print("%-10s exit %d  CPU %.1f s  peak %d MB  elapsed %.1f s" % (name, rc, cpu, mb, wall), flush=True)
        if rc: print(open(log, errors="replace").read()[-6000:]); sys.exit(1)

    if a.start == "c":
        shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
        shutil.copytree(os.path.join(work, "project", "src"), os.path.join(d, "src"))
        shutil.copytree(os.path.join(e1build.TOOL, "windows"), os.path.join(d, "src"), dirs_exist_ok=True)
        shutil.copy(os.path.join(work, "project", "elm.json"), d)
        env = dict(os.environ, FIRMIANA_SELFHOST="1", ELM_HOME=os.path.join(work, "home-bytes")); env.pop("FIRMIANA_HOME", None)
        step("win-c", [compiler, "make", "src/Terminal/SelfMain.fmn", "--output=firmiana.c", "+RTS", "-xn", "-A16m", "-M5g", "-RTS"], env)     # -M5g: as in e1build.py
    zlib = os.path.abspath(a.zlib) if a.zlib else zlib_sources(work)
    open(os.path.join(d, "firmiana.manifest"), "w").write(MANIFEST)
    open(os.path.join(d, "firmiana.rc"), "w").write('1 24 "firmiana.manifest"\n')
    subprocess.run([a.mingw.replace("-clang", "-windres"), "firmiana.rc", "firmiana.res.o"], cwd=d, check=True)
    # WIN-D4b3: the files of reactor's pages, as e1build.py left them (else written here)
    if not os.path.exists(os.path.join(work, "t5_assets.c")): e1build.assets.make(compiler, os.path.join(work, "t5_assets.c"), os.path.join(work, "assets"))
    files = kernels.sources() + [os.path.join(work, "t5_assets.c")] + [f for f in sorted(glob.glob(os.path.join(zlib, "*.c"))) if not os.path.basename(f).startswith("gz")]
    step("win-clang", [a.mingw, a.level, "-w"] + e1build.ccflags.GENERATED_C + ["firmiana.c"] + files + ["firmiana.res.o", "-I" + os.path.join(e1build.ROOT, "runtime"), "-I" + zlib,
         "-o", "fmn.exe", "-lm", "-static"] + LIBS, dict(os.environ))
    exe = os.path.join(d, "fmn.exe")
    print("executable: %s (%d bytes)" % (exe, os.path.getsize(exe)))


if __name__ == "__main__":
    main()
