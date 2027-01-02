#!/usr/bin/env python3
"""wintest.py -- RELEASE-2: tests the finished Windows kit on a Windows machine (.github/workflows/windows.yml).
  pins --release TAG ZIP..      prints .github/win/kits.sha256: the draft release that holds the zips, and their SHA-256
  fetch PINS OUT                gets those files from the draft release (gh, with GH_TOKEN and GH_REPO) and checks them
  run PINS KITS WORK LOGS       the steps of the kit's README as printed, then the automatic part of the test kit WIN-KIT2
                                (run.bat) with the download kit's fmn.exe and share\\; exit 1 on any failure
  selftest                      on Linux: planted failures must make `run`'s parts fail
PINS names two zips: the download kit (firmiana-*-windows-x86_64.zip) and the test kit (the other one).
run needs: LLVM_MINGW_ZIP (the llvm-mingw zip the README names), WASI_SDK_PATH and WASMTIME (wasmtime.exe)."""
import hashlib, json, os, re, shutil, subprocess, sys, tempfile, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "kit"))
import steps

SECTIONS = ["Unpack and set the PATH", "Install the C compiler", "A first program", "WebAssembly", "Desktop apps"]
GREETING = "Hello from Firmiana!"
KIT_NAME = re.compile(r"firmiana-(.+)-windows-x86_64\.zip$")
# the summary lines of run.bat's results.txt; each part of the test kit writes one, so a part that did not run is seen
SUMMARIES = [("native builds, run, test", r"^---- (\d+) passed, (\d+) failed, \d+ skipped"),
             ("repl and reactor", r"^---- (\d+) passed, (\d+) failed\s*$"),
             ("PowerShell", r"^---- PowerShell: (\d+) passed, (\d+) failed"),
             ("git packages", r"^---- gitpkg: (\d+) passed, (\d+) failed"),
             ("new since 20 December", r"^---- new: (\d+) passed, (\d+) failed")]


class Failed(Exception):
    pass


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""): h.update(block)
    return h.hexdigest()


def read_pins(path):
    """(release tag, {file name: sha256})"""
    tag, files = None, {}
    if not os.path.exists(path): raise Failed("no %s: it names the draft release and the SHA-256 of its zips (wintest.py pins)" % path)
    for line in open(path):
        w = line.split()
        if not w: continue
        if w[0] == "release" and len(w) == 2: tag = w[1]
        elif len(w) == 2 and re.fullmatch(r"[0-9a-f]{64}", w[0]) and re.fullmatch(r"[\w.+-]+\.zip", w[1]): files[w[1]] = w[0]
        elif not w[0].startswith("#"): raise Failed("%s: a line that is neither `release TAG` nor `SHA256  NAME.zip`: %r" % (path, line))
    kits = [n for n in files if KIT_NAME.match(n)]
    if not tag or len(files) != 2 or len(kits) != 1: raise Failed("%s must name the release, one download kit and one test kit" % path)
    return tag, files


def check_sums(files, folder):
    for name, want in sorted(files.items()):
        got = sha256(os.path.join(folder, name))
        if got != want: raise Failed("%s: SHA-256 is %s, expected %s" % (name, got, want))
        print("wintest: %s: SHA-256 %s, as expected" % (name, got))


def gh(*args, out=None):
    p = subprocess.run(["gh", "api"] + list(args), stdout=out or subprocess.PIPE, stderr=subprocess.PIPE)
    if p.returncode: raise Failed("gh api %s: %s" % (args[-1], p.stderr.decode(errors="replace")[-800:]))
    return p.stdout


def fetch(pins, into):
    tag, files = read_pins(pins)
    repo = os.environ["GH_REPO"]
    releases = json.loads(gh("--paginate", "--slurp", "repos/%s/releases?per_page=100" % repo))
    drafts = [r for page in releases for r in page if r["draft"] and r["tag_name"] == tag]
    if len(drafts) != 1:
        raise Failed("%d draft releases with the tag %s are visible to this token (a token needs push access to see drafts)" % (len(drafts), tag))
    os.makedirs(into, exist_ok=True)
    assets = {a["name"]: a["id"] for a in drafts[0]["assets"]}
    for name in files:
        if name not in assets: raise Failed("the draft release %s has no file %s" % (tag, name))
        with open(os.path.join(into, name), "wb") as f:
            gh("-H", "Accept: application/octet-stream", "repos/%s/releases/assets/%d" % (repo, assets[name]), out=f)
    check_sums(files, into)


def judge(results, wine=False):
    """the problems of a results.txt of run.bat (Wine has no PowerShell)"""
    bad = [l.strip() for l in results.split("\n") if l.startswith("FAIL")]
    for what, pattern in SUMMARIES:
        if wine and what == "PowerShell": continue
        found = re.findall(pattern, results.replace("\r", ""), re.M)
        if not found: bad.append("no summary line of the part '%s': it did not run to its end" % what)
        for passed, failed in found:
            if int(failed) or not int(passed): bad.append("%s: %s passed, %s failed" % (what, passed, failed))
    return bad


def magic(path, want):
    if not os.path.isfile(path): raise Failed("no %s" % os.path.basename(path))
    if open(path, "rb").read(len(want)) != want: raise Failed("%s is not the kind of file it should be" % os.path.basename(path))


def command(cmd, cwd, log, env=None, limit=600):
    p = subprocess.run(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=limit)
    out = p.stdout.decode("utf-8", "replace").replace("\r", "")
    log.write("$ %s\n%s\n(exit %d)\n" % (" ".join(cmd), out, p.returncode))
    if p.returncode: raise Failed("%s: exit code %d: %s" % (" ".join(cmd[:3]), p.returncode, out[-1500:]))
    return out


def readme_steps(kit_zip, work, logs):
    """the steps of the README as printed, in a folder that holds the two downloads; then a few checks of what they made"""
    os.makedirs(work)
    shutil.copy(kit_zip, work)
    shutil.copy(os.environ["LLVM_MINGW_ZIP"], os.path.join(work, "llvm-mingw-20261202-ucrt-x86_64.zip"))
    name = os.path.basename(kit_zip)[:-4]; version = KIT_NAME.match(os.path.basename(kit_zip)).group(1)
    with zipfile.ZipFile(kit_zip) as z: readme = os.path.join(work, "README.md"); open(readme, "wb").write(z.read(name + "/README.md"))
    env = dict(os.environ)
    for v in ("CC", "FIRMIANA_CC", "FIRMIANA_HOME"): env.pop(v, None)
    # `tar` is Windows' own, as on a user's machine: a runner may have Git's GNU tar before it, which cannot open a zip
    env["PATH"] = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32") + os.pathsep + env["PATH"]
    rc, out = steps.run(readme, SECTIONS, work, "cmd", env=env, limit=900)
    open(os.path.join(logs, "readme.txt"), "w", encoding="utf-8").write(out)
    if rc: raise Failed("the steps of the README: exit code %d\n%s" % (rc, out[-3000:]))
    hello = os.path.join(work, "hello")
    for want in ("firmiana " + version.split("-")[0], "based on Elm 0.19.3", GREETING):
        if want.lower() not in out.lower(): raise Failed("the steps of the README: the output does not hold %r" % want)
    magic(os.path.join(hello, "hello.exe"), b"MZ"); magic(os.path.join(hello, "hello.wasm"), b"\0asm"); magic(os.path.join(hello, "MyApp.exe"), b"MZ")
    # what the text of the README says beside its blocks
    fmn = os.path.join(work, name, "bin", "fmn.exe")
    with open(os.path.join(logs, "more.txt"), "w", encoding="utf-8") as log:
        for cmd in ([os.environ["WASMTIME"], "hello.wasm"], [fmn, "run", "src\\Hello.fmn"]):
            if GREETING not in command(cmd, hello, log, env): raise Failed("%s did not print %r" % (cmd[-1], GREETING))
        command([fmn, "make", "src\\Main.fmn"], hello, log, env); magic(os.path.join(hello, "index.html"), b"<!")
        command([fmn, "make", "src\\Hello.fmn", "--output=hello.js"], hello, log, env)
        js = 'const {Elm}=require("./hello.js"); Elm.Hello.init().ports.output.subscribe(s => console.log(s))'
        if GREETING not in command(["node", "-e", js], hello, log, env): raise Failed("node hello.js did not print %r" % GREETING)
    print("wintest: the steps of the README: ok")
    return os.path.join(work, name)


def test_kit(zip_path, download, work, logs):
    """run.bat of the test kit, with the download kit's share\\ (the C compiler in it as the README put it there)"""
    os.makedirs(work)
    with zipfile.ZipFile(zip_path) as z: z.extractall(work)
    top = os.listdir(work)
    if len(top) != 1: raise Failed("the test kit has not one folder at its top")
    kit = os.path.join(work, top[0])
    if sha256(os.path.join(kit, "bin", "fmn.exe")) != sha256(os.path.join(download, "bin", "fmn.exe")):
        raise Failed("the test kit's fmn.exe is not the download kit's")
    shutil.copytree(os.path.join(download, "share"), os.path.join(kit, "share"), ignore=shutil.ignore_patterns("llvm-mingw"))
    shutil.move(os.path.join(download, "share", "firmiana", "llvm-mingw"), os.path.join(kit, "share", "firmiana", "llvm-mingw"))
    env = dict(os.environ)
    for v in ("CC", "FIRMIANA_CC", "FIRMIANA_HOME", "WASI_SDK_PATH"): env.pop(v, None)
    try:
        with open(os.path.join(logs, "run.bat.txt"), "wb") as log:
            # stdin at its end: the `pause` of run.bat goes on
            subprocess.run(["cmd.exe", "/d", "/c", "run.bat"], cwd=kit, env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, timeout=1200)
    finally:
        results = os.path.join(kit, "results.txt")
        if os.path.exists(results): shutil.copy(results, logs)
    if not os.path.exists(results): raise Failed("run.bat wrote no results.txt")
    text = open(results, encoding="utf-8", errors="replace").read()
    print(text)
    bad = judge(text)
    if bad: raise Failed("WIN-KIT2:\n  " + "\n  ".join(bad))
    print("wintest: WIN-KIT2: ok")


def run(pins, kits, work, logs):
    tag, files = read_pins(pins)
    os.makedirs(logs, exist_ok=True)
    check_sums(files, kits)
    kit = [n for n in files if KIT_NAME.match(n)][0]; test = [n for n in files if n != kit][0]
    work = os.path.abspath(work); shutil.rmtree(work, ignore_errors=True)
    download = readme_steps(os.path.abspath(os.path.join(kits, kit)), os.path.join(work, "r"), os.path.abspath(logs))
    test_kit(os.path.abspath(os.path.join(kits, test)), download, os.path.join(work, "k"), os.path.abspath(logs))


def selftest():
    """each planted failure must give a non-zero exit status (or a finding), and the sound case none"""
    good = ("---- 61 passed, 0 failed, 0 skipped, 80 s\n---- 40 passed, 0 failed\n---- PowerShell: 5 passed, 0 failed\n"
            "---- gitpkg: 9 passed, 0 failed\n---- new: 20 passed, 0 failed, 60 s\n")
    readme = "# x\n\n## One\n\n```\necho Hello\nmkdir d\ncd d\n```\n\n## Two\n\n```elm\nmodule Hello exposing (..)\n```\n\n```\nmkdir src\ncp /dev/null src/x\n```\n"
    checks = []

    def check(name, ok): checks.append((name, ok)); print("selftest: %s %s" % ("ok  " if ok else "FAIL", name))
    check("the sound results.txt passes", judge(good) == [])
    check("a FAIL line is found", judge(good + "FAIL planted\n") != [])
    check("a failed count is found", judge(good.replace("9 passed, 0 failed", "9 passed, 1 failed")) != [])
    check("a missing part is found", judge(good.replace("---- gitpkg: 9 passed, 0 failed\n", "")) != [])
    check("no check passed is found", judge(good.replace("20 passed", "0 passed")) != [])
    with tempfile.TemporaryDirectory() as tmp:
        md = os.path.join(tmp, "README.md"); open(md, "w").write(readme)
        me = [sys.executable, os.path.join(HERE, "..", "kit", "steps.py")]

        def status(*args):
            work = tempfile.mkdtemp(dir=tmp)
            return subprocess.run(me + [md, work] + list(args), capture_output=True).returncode
        check("sound steps give exit status 0", status("One", "--expect", "Hello") == 0)
        check("a missing output gives a red run", status("One", "--expect", "Goodbye") != 0)
        check("a missing section gives a red run", status("One", "Three") != 0)
        open(md, "w").write(readme.replace("echo Hello", "false\necho Hello"))
        check("a failing command gives a red run", status("One", "--expect", "Hello") != 0)
        # the whole program: a wrong checksum, and no pins
        names = ["firmiana-0.0.0-windows-x86_64.zip", "testkit.zip"]
        for n in names: open(os.path.join(tmp, n), "w").write(n)
        pins = os.path.join(tmp, "kits.sha256")
        open(pins, "w").write("release t\n" + "".join("%s  %s\n" % (sha256(os.path.join(tmp, n)), n) for n in names))
        check_sums(read_pins(pins)[1], tmp)
        open(os.path.join(tmp, names[1]), "a").write("planted")
        for label, p in (("a wrong SHA-256 gives a red run", pins), ("no kits.sha256 gives a red run", pins + ".none")):
            r = subprocess.run([sys.executable, os.path.abspath(__file__), "run", p, tmp, os.path.join(tmp, "w"), os.path.join(tmp, "logs")], capture_output=True)
            check(label, r.returncode == 1 and b"wintest: FAIL" in r.stdout)
    bad = [n for n, ok in checks if not ok]
    print("selftest: %d checks, %d failed" % (len(checks), len(bad)))
    sys.exit(1 if bad else 0)


def main():
    # Windows Python writes redirected output as cp1252: a character of results.txt outside it must not end the script
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    a = sys.argv[1:]
    try:
        if a[:1] == ["selftest"]: selftest()
        elif a[:1] == ["pins"] and len(a) == 5 and a[1] == "--release":
            print("release %s" % a[2])
            for p in a[3:]: print("%s  %s" % (sha256(p), os.path.basename(p)))
        elif a[:1] == ["fetch"] and len(a) == 3: fetch(a[1], a[2])
        elif a[:1] == ["run"] and len(a) == 5: run(*a[1:])
        else: sys.exit(__doc__)
    except (Failed, steps.StepsError, subprocess.TimeoutExpired, OSError, KeyError) as e:
        print("wintest: FAIL %s: %s" % (type(e).__name__, e) if not isinstance(e, Failed) else "wintest: FAIL %s" % e)
        sys.exit(1)


if __name__ == "__main__":
    main()
