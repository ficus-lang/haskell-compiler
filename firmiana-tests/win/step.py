#!/usr/bin/env python3
"""WIN-A: the gate step `win` (docs/notes/WIN-A.md). `fmn make --target=win64` from Linux, checked under Wine.

  step.py --elm COMPILER --elm-home DIR [--mingw-root DIR] [--keep]

The Windows kit (kit.py --wine; since WIN-B with the event loop, stdin, C shims, threads, the workers and a native reactor), then: the output names, the target flag, the C compiler lookup and its message, the PE headers and
the manifest (llvm-readobj), a "c-ffi" shim, and the Windows .gui: the lookup of share/firmiana/gui-native-win64 and share/firmiana/
gui-host.exe in a scratch kit with stand-in files. SKIP without Wine or llvm-mingw ($FIRMIANA_MINGW, else tools/llvm-mingw-20261202
beside the repository); the WebAssembly app checks also need a wasi-sdk.
"""
import argparse, json, os, re, shutil, struct, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TESTS = os.path.join(ROOT, "firmiana-tests")
RUNTIME = os.path.join(ROOT, "runtime")
sys.dont_write_bytecode = True
sys.path[:0] = [os.path.join(TESTS, "io"), os.path.join(TESTS, "attach")]
import run as io  # noqa: E402

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
MESSAGE = ["llvm-mingw 20261202", "https://github.com/mstorsjo/llvm-mingw/releases/tag/20261202", "--cc", "FIRMIANA_CC"]

count, failed = 0, 0


SHIM_C = """#include <stdio.h>
__attribute__((constructor)) static void my_shim_start(void) { fputs("shim linked\\n", stderr); }
"""


def check(name, ok, detail=""):
    global count, failed
    count += 1
    if not ok:
        failed += 1
        print("FAIL %s: %s" % (name, str(detail)[-1500:]), flush=True)


def read(p):
    with open(p, "rb") as f:
        return f.read()


def write(p, data):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode())


def signed_pe():
    """a PE32+ file as far as the payload rules look: 512 bytes, then a 64 byte certificate table named by the security directory"""
    d = bytearray(512)
    d[0:2] = b"MZ"
    struct.pack_into("<I", d, 60, 64)
    d[64:68] = b"PE\0\0"
    struct.pack_into("<H", d, 64 + 24, 0x20B)
    struct.pack_into("<II", d, 64 + 24 + 144, 512, 64)
    return bytes(d) + b"C" * 64


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("--mingw-root", default=os.environ.get("FIRMIANA_MINGW") or os.path.join(os.path.dirname(ROOT), "tools", "llvm-mingw-20261202"))
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    mingw_bin = os.path.join(os.path.abspath(a.mingw_root), "bin")
    mingw = os.path.join(mingw_bin, "x86_64-w64-mingw32-clang")
    if not os.path.isfile(mingw):
        print("win: SKIP (no llvm-mingw at %s)" % a.mingw_root)
        return 0
    if not shutil.which("wine"):
        print("win: SKIP (wine is not installed)")
        return 0
    elm = os.path.abspath(a.elm)
    home = os.path.abspath(a.elm_home)
    if os.path.basename(home) == "0.19.3":
        home = os.path.dirname(home)
    work = tempfile.mkdtemp(prefix="win-step.")
    prefix = os.path.join(work, "wine")
    wenv = dict(os.environ, WINEPREFIX=prefix, WINEDEBUG="-all", WINEDLLOVERRIDES="mscoree,mshtml=")
    # no compiler from the caller's environment: each check names its own
    base = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home, TMPDIR=work)
    base.pop("FIRMIANA_CC", None)
    base.pop("CC", None)
    base["PATH"] = os.pathsep.join(p for p in base["PATH"].split(os.pathsep) if not os.path.exists(os.path.join(p, "x86_64-w64-mingw32-clang")))
    with_mingw = dict(base, PATH=mingw_bin + os.pathsep + base["PATH"])
    try:
        run_checks(elm, mingw, mingw_bin, home, work, wenv, base, with_mingw)
    finally:
        subprocess.run(["wineserver", "-k"], env=wenv, capture_output=True)      # this prefix's server only
        if a.keep:
            print("kept", work)
        else:
            shutil.rmtree(work, ignore_errors=True)
    print("win: %d cases, %d failed" % (count, failed))
    return 1 if failed else 0


def run_checks(elm, mingw, mingw_bin, home, work, wenv, base, with_mingw):
    def make(cwd, *args, env=None, compiler=elm):
        r = subprocess.run([compiler, "make"] + list(args) + ["+RTS", "-M6g", "-RTS"], cwd=cwd, env=env or with_mingw, capture_output=True, text=True, timeout=900)
        return r.returncode, r.stdout + r.stderr

    def wine(exe, cwd):
        return subprocess.run(CAP + ["timeout", "600", "wine", exe], cwd=cwd, env=wenv, capture_output=True, timeout=900)

    def readobj(*args):
        return subprocess.run([os.path.join(mingw_bin, "llvm-readobj")] + list(args), capture_output=True, text=True, timeout=120).stdout

    def imports(exe):
        return [d.lower() for d in re.findall(r"^\s*Name: (\S+\.dll)$", readobj("--coff-imports", exe), re.M | re.I)]

    def refused(name, cwd, words, *args, env=None, out=None, compiler=elm):
        code, text = make(cwd, *args, env=env, compiler=compiler)
        check(name, code != 0 and all(w in text for w in words) and not (out and os.path.exists(os.path.join(cwd, out))), text)

    def project(name, case_dir):
        proj = os.path.join(work, name)
        io.setup(case_dir, proj)
        return proj

    # 1. the kit (suite, runtime tests, the probe programs, which it builds with --target=win64)
    r = subprocess.run([sys.executable, "-B", os.path.join(HERE, "kit.py"), "--elm", elm, "--mingw", mingw, "--elm-home", home,
                        "--out", os.path.join(work, "kit"), "--wine", wenv["WINEPREFIX"]], env=base, capture_output=True, text=True, timeout=3600)
    m = re.search(r"^wine: (\d+) of (\d+) PASS( \(and iod-dirs-raw: skipped, Wine cannot\))?$", r.stdout, re.M)
    check("the kit under Wine", r.returncode == 0 and m and m.group(1) == m.group(2) and int(m.group(2)) >= 52,
          "; ".join(l for l in (r.stdout + r.stderr).split("\n") if l and not l.startswith(("built ", "SKIP ", "INFO ", "PASS "))))

    # 2. names and the report: NAME and NAME.exe both write NAME.exe
    p = project("names", os.path.join(HERE, "probe"))
    code, text = make(p, "src/Main.fmn", "--output=lin", env=base)
    check("the Linux build of the probe", code == 0, text)
    want = subprocess.run(CAP + [os.path.join(p, "lin")], capture_output=True, timeout=600).stdout if code == 0 else None
    for out in ("app", "app.exe"):
        for f in ("app", "app.exe", "app.exe.exe"):
            if os.path.exists(os.path.join(p, f)):
                os.remove(os.path.join(p, f))
        code, text = make(p, "src/Main.fmn", "--output=" + out, "--target=win64")
        check("--output=%s writes app.exe and reports it" % out, code == 0 and re.search(r"> app\.exe\b", text)
              and os.path.isfile(p + "/app.exe") and not os.path.exists(p + "/app") and not os.path.exists(p + "/app.exe.exe"), text)
    got = wine("app.exe", p)
    check("app.exe under Wine prints what the Linux build prints", want is not None and got.returncode == 0 and got.stdout == want, got)
    code, text = make(p, "src/Main.fmn", "--target=win64")
    check("no --output: a Cli.program gives Main.exe", code == 0 and os.path.isfile(p + "/Main.exe") and "Main.exe" in text, text)
    code, text = make(p, "src/Main.fmn", "--output=dbg", "--target=win64", "--debug")
    check("--debug builds", code == 0 and os.path.isfile(p + "/dbg.exe"), text)

    # 3. the PE headers (GUI-W-DESIGN section 8) and the manifest
    if os.path.isfile(p + "/app.exe"):
        h = readobj("--file-headers", "--coff-load-config", p + "/app.exe")
        for flag in ("IMAGE_DLL_CHARACTERISTICS_DYNAMIC_BASE", "IMAGE_DLL_CHARACTERISTICS_HIGH_ENTROPY_VA", "IMAGE_DLL_CHARACTERISTICS_NX_COMPAT",
                     "IMAGE_DLL_CHARACTERISTICS_GUARD_CF", "CF_INSTRUMENTED", "IMAGE_SUBSYSTEM_WINDOWS_CUI"):
            check("PE: " + flag, flag in h, h[:1500])
        dlls = imports(p + "/app.exe")
        check("PE: -static, only the UCRT and KERNEL32 are imported", dlls and all(d == "kernel32.dll" or d.startswith("api-ms-win-crt-") for d in dlls), dlls)
        nm = subprocess.run([os.path.join(mingw_bin, "llvm-nm"), p + "/app.exe"], capture_output=True, text=True, timeout=120).stdout
        check("PE: the stack protector is linked", "__stack_chk_fail" in nm, nm[:300])
        res = readobj("--coff-resources", p + "/app.exe")
        data = read(p + "/app.exe")
        check("the manifest resource: UTF-8 code page", "MANIFEST" in res and b"<activeCodePage " in data and b">UTF-8</activeCodePage>" in data
              and b"Common-Controls" not in data, res)

    # 4. the C compiler: --cc, else FIRMIANA_CC, else PATH; it must target the UCRT
    refused("no Windows compiler on PATH", p, ["NO WINDOWS C COMPILER", "I found none"] + MESSAGE, "src/Main.fmn", "--output=no", "--target=win64",
            env=base, out="no.exe")
    refused("--cc of a Linux compiler", p, ["NO WINDOWS C COMPILER", "does not build them"] + MESSAGE, "src/Main.fmn", "--output=no", "--target=win64", "--cc=gcc", out="no.exe")
    refused("--cc that is not there", p, ["NO WINDOWS C COMPILER", "cannot be found"], "src/Main.fmn", "--output=no", "--target=win64", "--cc=nope-cc", out="no.exe")
    refused("a mingw compiler for msvcrt, not the UCRT", p, ["NO WINDOWS C COMPILER", "does not build them"], "src/Main.fmn", "--output=no", "--target=win64",
            "--cc=%s -D__MSVCRT_VERSION__=0x700" % mingw, out="no.exe")
    refused("FIRMIANA_CC is used (and is then the only candidate)", p, ["NO WINDOWS C COMPILER", "from FIRMIANA_CC"], "src/Main.fmn", "--output=no", "--target=win64",
            env=dict(with_mingw, FIRMIANA_CC="gcc"), out="no.exe")
    code, text = make(p, "src/Main.fmn", "--output=viaenv", "--target=win64", env=dict(base, FIRMIANA_CC=mingw, CC="false"))
    check("FIRMIANA_CC names the compiler (CC is not used)", code == 0 and os.path.isfile(p + "/viaenv.exe"), text)

    # 5. a "c-ffi" shim is compiled by the Windows compiler and linked; a program with a pure `extern` (WIN-B) builds, and threads and
    #    the loop's wait bring no DLL beside Winsock; FileSystem (WIN-C; its cases are in the kit) brings none, and icu.dll is not
    #    imported: programs start without it
    f = project("shim", os.path.join(HERE, "probe"))
    write(f + "/c/shim.c", SHIM_C)
    ej = json.loads(read(f + "/elm.json"))
    ej["firmiana"] = {"c-ffi": {"sources": ["c/shim.c"]}}
    write(f + "/elm.json", json.dumps(ej))
    code, text = make(f, "src/Main.fmn", "--output=fx", "--target=win64")
    check("a program with a c-ffi shim builds for Windows", code == 0, text)
    if code == 0:
        got = wine("fx.exe", f)
        check("the shim is in the program (Wine)", got.returncode == 0 and b"shim linked" in got.stderr, got)
    x = project("extern", os.path.join(TESTS, "ffi", "cases", "ffi-int"))
    write(x + "/c/fixture.c", read(os.path.join(TESTS, "ffi", "fixture", "fixture.c")))
    ej = json.loads(read(x + "/elm.json"))
    ej["firmiana"] = {"c-ffi": {"sources": ["c/fixture.c"], "include-dirs": [RUNTIME]}}
    write(x + "/elm.json", json.dumps(ej))
    code, text = make(x, "src/Main.fmn", "--output=fx", "--target=win64")
    check("a program with a pure extern builds for Windows", code == 0, text)
    if code == 0:
        got = wine("fx.exe", x)
        check("the extern is called (Wine)", got.returncode == 0 and got.stdout == read(os.path.join(TESTS, "ffi", "cases", "ffi-int", "expected.out")), got)
        check("PE: the loop and winpthreads bring only ws2_32.dll", not [d for d in imports(x + "/fx.exe") if d not in ("kernel32.dll", "ws2_32.dll") and not d.startswith("api-ms-win-crt-")],
              imports(x + "/fx.exe"))
    y = project("fs", os.path.join(TESTS, "io", "cases", "iod-nodeps"))
    z = project("zone", os.path.join(HERE, "cases", "win-zone"))
    ej = json.loads(read(z + "/elm.json"))
    ej["dependencies"]["direct"]["elm/time"] = "1.0.0"
    ej["dependencies"]["indirect"].pop("elm/time", None)
    write(z + "/elm.json", json.dumps(ej))
    for name, proj in (("FileSystem", y), ("Time.getZoneName", z)):
        code, text = make(proj, "src/Main.fmn", "--output=fs", "--target=win64")
        check("a program that uses %s builds for Windows" % name, code == 0, text)
        if code == 0:
            dlls = imports(proj + "/fs.exe")
            check("PE: %s imports only the UCRT and KERNEL32" % name, dlls and all(d == "kernel32.dll" or d.startswith("api-ms-win-crt-") for d in dlls), dlls)

    # 6. the target flag and the output name
    refused("NAME.exe without --target=win64", p, ["WINDOWS OUTPUT", "--target=win64"], "src/Main.fmn", "--output=no.exe", out="no.exe")
    refused("--target=win64 with NAME.wasm", p, ["WINDOWS OUTPUT"], "src/Main.fmn", "--output=no.wasm", "--target=win64", out="no.wasm")
    refused("--target=win64 with NAME.js", p, ["WINDOWS OUTPUT"], "src/Main.fmn", "--output=no.js", "--target=win64", out="no.js")
    refused("--target=win64 without --output on a program that is not a Cli.program", x, ["WINDOWS OUTPUT", "--output=app.gui"],
            "src/Main.fmn", "--target=win64", out="index.html")
    refused("--target=win64-wasm without a .gui", p, ["WINDOWS WASM APP"], "src/Main.fmn", "--output=no", "--target=win64-wasm", out="no.exe")

    # 7. the Windows .gui: the files of a scratch kit (rev 804: beside the Linux ones)
    kit = os.path.join(work, "scratchkit")
    firmiana, share = kit + "/bin/fmn", kit + "/share/firmiana"
    write(firmiana, read(elm))
    os.chmod(firmiana, 0o755)
    write(share + "/gui-host", b"the Linux host, not to be used")
    write(share + "/gui-native/libfmngui.a", b"the Linux library, not to be used")
    g = os.path.join(work, "gui")
    os.makedirs(g)
    r = subprocess.run([firmiana, "init"], cwd=g, env=base, input="y\n", capture_output=True, text=True, timeout=600)
    check("fmn init", r.returncode == 0, r.stdout + r.stderr)

    refused("native .gui without the Windows library", g, ["NO NATIVE GUI LIBRARY FOR WINDOWS", share + "/gui-native-win64/libfmngui.a"],
            "src/Main.fmn", "--output=a.gui", "--target=win64", compiler=firmiana, out="a.exe")
    # a stand-in libfmngui.a (only a main), the real fmn_host.h and a link.txt: the whole native recipe runs
    native = share + "/gui-native-win64"
    write(native + "/libfmngui.a", b"")
    refused("native .gui without fmn_host.h", g, ["NO NATIVE GUI LIBRARY FOR WINDOWS", native + "/fmn_host.h"],
            "src/Main.fmn", "--output=a.gui", "--target=win64", compiler=firmiana, out="a.exe")
    write(native + "/fmn_host.h", read(os.path.join(RUNTIME, "fmn_host.h")))
    refused("native .gui without link.txt", g, ["NO NATIVE GUI LIBRARY FOR WINDOWS", native + "/link.txt"],
            "src/Main.fmn", "--output=a.gui", "--target=win64", compiler=firmiana, out="a.exe")
    write(native + "/link.txt", "{dir}/libfmngui.a\n")
    write(work + "/standin.c", "int main(void) { return 0; }\n")
    os.remove(native + "/libfmngui.a")
    for cmd in ([mingw, "-c", work + "/standin.c", "-o", work + "/standin.o"], [os.path.join(mingw_bin, "llvm-ar"), "rcs", native + "/libfmngui.a", work + "/standin.o"]):
        subprocess.run(cmd, check=True, capture_output=True, timeout=120)
    refused("native .gui without a Windows compiler names --target=win64-wasm", g, ["NO C COMPILER FOR A NATIVE GUI APP", "--target=win64-wasm"] + MESSAGE,
            "src/Main.fmn", "--output=a.gui", "--target=win64", env=base, compiler=firmiana, out="a.exe")
    code, text = make(g, "src/Main.fmn", "--output=a.gui", "--target=win64", compiler=firmiana)
    ok = code == 0 and os.path.isfile(g + "/a.exe") and not os.path.exists(g + "/a.gui")
    check("native .gui links with the stand-in library: writes a.exe and says so", ok and "wrote a.exe" in text and re.search(r"> a\.exe\b", text), text)
    if ok:
        data = read(g + "/a.exe")
        h = readobj("--file-headers", "--coff-load-config", g + "/a.exe")
        check("native .gui: a GUI subsystem program with the hardening flags", all(f in h for f in ("IMAGE_SUBSYSTEM_WINDOWS_GUI", "IMAGE_DLL_CHARACTERISTICS_DYNAMIC_BASE",
              "IMAGE_DLL_CHARACTERISTICS_HIGH_ENTROPY_VA", "IMAGE_DLL_CHARACTERISTICS_NX_COMPAT", "IMAGE_DLL_CHARACTERISTICS_GUARD_CF", "CF_INSTRUMENTED")), h[:1500])
        check("native .gui: the manifest has UTF-8, DPI awareness and the common controls", all(w in data for w in (b">UTF-8</activeCodePage>", b"PerMonitorV2", b"Common-Controls")))
        check("native .gui: packed by the compiler, the linked program removed", data[-8:] == b"FIRMIGUI" and not os.path.exists(g + "/elm-stuff/firmiana-gui/app.exe"))

    refused("WASM .gui without gui-host.exe", g, ["NO GUI HOST FOR WINDOWS", share + "/gui-host.exe"],
            "src/Main.fmn", "--output=w.gui", "--target=win64-wasm", compiler=firmiana, out="w.exe")
    if not (os.environ.get("WASI_SDK_PATH") or os.path.isdir("/opt/wasi-sdk")):
        print("win: the packed WebAssembly app is not checked (no wasi-sdk)")
        return
    for label, host, kept in (("unsigned", b"MZ stand-in host " + bytes(range(256)) * 20, None), ("signed", signed_pe(), 512)):
        write(share + "/gui-host.exe", host)
        code, text = make(g, "src/Main.fmn", "--output=w.gui", "--target=win64-wasm", compiler=firmiana)
        ok = code == 0 and os.path.isfile(g + "/w.exe") and not os.path.exists(g + "/w.gui")
        check("WASM .gui (%s host): writes w.exe and says so" % label, ok and "wrote w.exe" in text and re.search(r"> w\.exe\b", text), text)
        if not ok:
            continue
        data = read(g + "/w.exe")
        t = data[-64:]
        page_off = struct.unpack("<Q", t[:8])[0]
        head = data[:page_off]
        if kept is None:
            same = head == host
        else:
            entry = 64 + 24 + 144
            same = head == host[:entry] + bytes(8) + host[entry + 8:kept]
        check("WASM .gui (%s host): the payload follows the host" % label, t[56:] == b"FIRMIGUI" and same and b"<" in data[page_off:page_off + 200]
              and (kept is None or "signature" in text), (len(head), len(host), text))


if __name__ == "__main__":
    sys.exit(main())
