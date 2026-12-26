"""GUI-R5c (GUI planner rev 560): on the IPC page, elm/file's drop of the File handles the program has not held (runtime/fmn_wasm_file.js,
at the end of the task that made them) waits for firmianaChannel.settled(), so the native program's hold (the "fh" item, in a later
batch) comes first. The WEB-file programs that make handles (FMeta: File.Select's answers; FDecode: the Files of an event's
snapshot) run under firmiana-tests/webfile/drive.mjs as the WASM page (mode wasm) and as the IPC page behind firmiana-tools/dom/ipc_host.mjs
(modes ipc, ipcasync, ipcpost): the outputs must be equal and every handle released by the end ("HANDLES 0"). The control run, ipcpost
without settled() (IPC_NO_SETTLED=1, the page before R5c on a host that posts its batches), must differ: it is the bug (gui-host
GuiFile's XFAIL), so the case shows that the fix is what makes the other runs equal."""
import os, shutil
import shimtext

CASES = ["FMeta", "FDecode"]


def run_cases(elm, home, work, repo, sh, cap):
    """[(ok, line)] for the R5c cases"""
    webfile = os.path.join(repo, "firmiana-tests", "webfile")
    runtime = os.path.join(repo, "runtime")
    drive = os.path.join(webfile, "drive.mjs")
    res = []
    for name in CASES:
        d = os.path.join(work, "r5c-" + name)
        shutil.copytree(os.path.join(webfile, "project"), d, ignore=shutil.ignore_patterns("elm-stuff"))
        for f in os.listdir(os.path.join(d, "src")):
            os.rename(os.path.join(d, "src", f), os.path.join(d, "src", f[:-4] + ".fmn"))
        rc, out, err = sh([elm, "make", "src/%s.fmn" % name, "--output=x.mjs"], d, dict(os.environ, ELM_HOME=home))
        if rc != 0:
            res.append((False, "FAIL R5c %s: make failed\n%s" % (name, (out + err)[-600:])))
            continue
        with open(os.path.join(d, "x.mjs"), encoding="utf-8") as f:
            mjs = f.read()
        with open(os.path.join(runtime, "fmn_transport_wasm.js"), encoding="utf-8") as f:
            wasm_t = f.read().replace("__FMN_WASM_FILE__", "x.wasm")
        with open(os.path.join(runtime, "fmn_transport_ipc.js"), encoding="utf-8") as f:
            ipc_t = f.read()
        ipc = shimtext.swap(mjs, wasm_t, ipc_t)
        if ipc is None:
            res.append((False, "FAIL R5c %s: x.mjs does not hold the WASM transport's text once" % name))
            continue
        with open(os.path.join(d, "ipc.mjs"), "w", encoding="utf-8") as f:
            f.write(ipc)
        node = cap + ["node", "--max-old-space-size=2048", drive]
        runs = {}
        for mode, extra in (("wasm", {}), ("ipc", {}), ("ipcasync", {}), ("ipcpost", {}), ("control", {"IPC_NO_SETTLED": "1"})):
            m = "ipcpost" if mode == "control" else mode
            env = dict(os.environ, IPC_WASM=os.path.join(d, "x.wasm"), **extra)
            rc, out, err = sh(node + [m, "x.mjs" if m == "wasm" else "ipc.mjs", name, "http://127.0.0.1:9/"], d, env)
            runs[mode] = (rc, out, err)
        bad = []
        for mode in ("wasm", "ipc", "ipcasync", "ipcpost"):
            rc, out, err = runs[mode]
            if rc != 0 or "done" not in out:
                bad.append("%s: exit %d %s" % (mode, rc, (out + err)[-300:]))
            elif "HANDLES 0" not in err:
                bad.append("%s: handles left (%s)" % (mode, [l for l in err.splitlines() if l.startswith("HANDLES")]))
            elif mode != "wasm" and out != runs["wasm"][1]:
                bad.append("%s: output differs from wasm\n--- wasm\n%s--- %s\n%s" % (mode, runs["wasm"][1][:1200], mode, out[:1200]))
        control = runs["control"][1] != runs["wasm"][1]
        if not control:
            bad.append("the control (ipcpost without settled()) equals wasm: the case does not reach the bug")
        if bad:
            res.append((False, "FAIL R5c %s: %s" % (name, "; ".join(bad))))
        else:
            res.append((True, "ok R5c %s (%d port lines, the control without settled() differs)" % (name, runs["wasm"][1].count("\n"))))
    return res
