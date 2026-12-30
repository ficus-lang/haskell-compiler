#!/usr/bin/env python3
"""WEB-file (docs/WEB-KERNELS-AUDIT.md section 2): elm/file (File, File.Select, File.Download) on the WASM reactor against Elm 0.19.3.

Each case is a Browser.element of firmiana-tests/webfile/project (src/F*.elm, the shared port module src/Common.elm) that prints its
results on its port. It is built by bin/elm0193 (JavaScript) and by the compiler under test (`make src/X.fmn --output=x.mjs`: the
reactor with the shim), and both run under node with jsdom (drive.mjs: File.Select's input answered by a simulated "change" with
jsdom Files, as Elm's kernel reads it; downloads checked by the captured click of the link: name, target, the Blob's bytes); the
traces must be equal. Cases:
  - FMeta: Select.file and files (accept, multiple), name, mime, size, lastModified, Debug.toString, ==, toString, toBytes,
    toUrl, a read killed before its answer;
  - FDecode: File.decoder in event handlers (a list from target.files, a kept Json.Value decoded later, failures);
  - FDownload: Download.string, bytes, url (same origin, another origin: target _blank, which stays on Elm's one link);
  - FHttp: Http.fileBody and filePart (the WEB-http test server's /echo; WEB-http refused them before WEB-file).
Plus, for the WASM runs: every File handle is released by the end (the program's last update frees its Files: "HANDLES 0" before
app.stop()); FMeta and FDecode again with a budget of 2 steps a drain (FMN_WASM_YIELD_STEPS=2: answers and events held while
work is queued); a native executable and C output of FMeta are refused at compile time ("FILES WITHOUT A BROWSER"); the
compiler's JavaScript for FMeta is byte identical to elm0193's.
Prints `webfile: N cases, F failed`. Needs WASI_SDK_PATH and firmiana-tools/dom/node_modules (jsdom)."""
import argparse, concurrent.futures, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
PROJECT = os.path.join(HERE, "project")
SERVER = os.path.join(REPO, "firmiana-tests", "webhttp", "server.mjs")
CASES = ["FMeta", "FDecode", "FDownload", "FHttp"]
YIELD = ["FMeta", "FDecode"]
sys.path.insert(0, os.path.join(HERE, ".."))
import jsid_diff      # noqa: E402     COMPAT-3

CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]


def sh(cmd, cwd, env=None, timeout=900):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


def project(d, fmn):
    shutil.copytree(PROJECT, d, ignore=shutil.ignore_patterns("elm-stuff"))
    if fmn:
        for f in os.listdir(os.path.join(d, "src")):
            os.rename(os.path.join(d, "src", f), os.path.join(d, "src", f[:-4] + ".fmn"))
    return d


def drive(mode, js, name, flags, cwd, env=None):
    return sh(CAP + ["node", "--max-old-space-size=2048", os.path.join(HERE, "drive.mjs"), mode, js, name, flags], cwd, env, timeout=60)


def handles(err):
    m = re.search(r"^HANDLES (\d+)$", err, re.M)
    return int(m.group(1)) if m else -1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--only", default="")
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    only = [c for c in a.only.split(",") if c]
    cases = [c for c in CASES if not only or c in only]
    work = tempfile.mkdtemp(prefix="webfile.")
    env = dict(os.environ, ELM_HOME=a.elm_home, FIRMIANA_HOME=a.elm_home)
    server = subprocess.Popen(["node", SERVER], stdout=subprocess.PIPE, text=True)
    failed, n = [], 0
    try:
        port, _refused = server.stdout.readline().split()
        base = "http://127.0.0.1:%s" % port
        # Elm: one build of every case
        de = project(os.path.join(work, "elm"), False)
        rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make"] + ["src/%s.elm" % c for c in cases] + ["--output=elm.js"], de, env)
        if rc != 0:
            print("FAIL elm0193 build\n" + (out + err)[-1500:])
            print("webfile: 0 cases, 1 failed")
            return 1

        def one(name):
            d = project(os.path.join(work, name), True)
            rc, out, err = sh([elm, "make", "src/%s.fmn" % name, "--output=%s.mjs" % name.lower()], d, env)
            if rc != 0: return [(name, False, "build failed\n" + (out + err)[-1500:])]
            res = []
            rc, exp, err = drive("elm", os.path.join(de, "elm.js"), name, base, de)
            if rc != 0 or "done" not in exp.split("\n"): return [(name, False, "Elm run failed (%d)\n%s" % (rc, (exp + err)[-800:]))]
            legs = [("", None)] + ([(" yield", dict(os.environ, FMN_WASM_YIELD_STEPS="2"))] if name in YIELD else [])
            for leg, lenv in legs:
                rc, got, err = drive("wasm", "%s.mjs" % name.lower(), name, base, d, lenv)
                ok = rc == 0 and got == exp
                res.append((name + leg, ok, "" if ok else "status %d\n--- elm\n%s--- fmn\n%s%s" % (rc, exp, got, err[-800:])))
                h = handles(err)
                res.append((name + leg + " handles", h == 0, "" if h == 0 else "%d File handles kept at the end (-1: not reported)\n%s" % (h, err[-800:])))
            if name == "FMeta":
                for out_name in ("fmeta", "fmeta.c"):
                    rc, out, err = sh([elm, "make", "src/FMeta.fmn", "--output=" + out_name], d, env)
                    ok = rc != 0 and "FILES WITHOUT A BROWSER" in out + err and not os.path.exists(os.path.join(d, out_name))
                    res.append(("FMeta native " + out_name, ok, "" if ok else "status %d\n%s" % (rc, (out + err)[-800:])))
            return res

        with concurrent.futures.ThreadPoolExecutor(max_workers=a.j) as ex:
            for res in ex.map(one, cases):
                for name, ok, why in res:
                    n += 1
                    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + why))
                    if not ok: failed.append(name)
        # ERR-1: a command (no reactor, no shim) of a program that uses elm/file links and runs under wasmtime
        if not only or "command" in only:
            dc = project(os.path.join(work, "command"), True)
            rc, out, err = sh([elm, "make", "src/FCommand.fmn", "--output=fcommand.wasm", "--target=wasm"], dc, env)
            if rc == 0: rc, out, err = sh(CAP + ["wasmtime", "run", "fcommand.wasm"], dc, env, timeout=60)
            ok = rc == 0 and "decoded: Nothing" in out + err
            n += 1
            print(("ok   " if ok else "FAIL ") + "command FCommand" + ("" if ok else ": status %d\n%s" % (rc, (out + err)[-1200:])))
            if not ok: failed.append("command")
        # the JavaScript of an elm/file program is Elm's
        if not only or "jsid" in only:
            dj = project(os.path.join(work, "jsid"), False)
            rc1, o1, e1 = sh([os.path.join(WS, "bin", "elm0193"), "make", "src/FMeta.elm", "--output=a.js"], dj, env)
            rc2, o2, e2 = sh([elm, "make", "src/FMeta.elm", "--output=b.js"], dj, env)
            ja, jb = os.path.join(dj, "a.js"), os.path.join(dj, "b.js")     # COMPAT-3: or a difference of jsid-expect.txt
            same = rc1 == 0 and rc2 == 0 and (open(ja, "rb").read() == open(jb, "rb").read() or bool(jsid_diff.reason("webfile/FMeta", "dev", ja, jb)))
            n += 1
            print(("ok   " if same else "FAIL ") + "jsid FMeta" + ("" if same else ": %d %d\n%s" % (rc1, rc2, (o1 + e1 + o2 + e2)[-800:])))
            if not same: failed.append("jsid")
    finally:
        server.terminate()
        if a.keep: print("kept: " + work)
        else: shutil.rmtree(work, ignore_errors=True)
    print("webfile: %d cases, %d failed" % (n, len(failed)))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
