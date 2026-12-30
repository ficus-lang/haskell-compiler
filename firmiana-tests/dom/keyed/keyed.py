"""KEYED-1 (docs/notes/KEYED-1.md): Html.Keyed with duplicate keys, against Elm under jsdom. Used by ../run.py; alone:
  keyed.py --elm BIN --elm-home DIR [--module KFuzz] [--first 1] [--count 300] [--native 40] [--steps 8]
           [--vdom 1.0.0] [--fmn] [--flags="--debug"]...
(another elm/virtual-dom, which DIR must have; the program as .fmn; the JavaScript builds' flags in place of JS below)

A program of src/ draws a picture twice: #live by the diff from the picture before, #fresh from nothing. A page is whole when both
have the same nodes and their handlers send the same messages. Elm 0.19.3 itself leaves a broken page, or throws, in two cases:
  A  duplicate keys: a stale yNextKey in _VirtualDom_diffKeyedKids (an old child stays that the view does not have);
  B  a node under Html.lazy is redrawn (another element) while its keyed entry moves, or as the program's root: the new node is
     lost, as a thunk's patch has no DOM node.
Firmiana repairs both, in WebAssembly and in JavaScript (Firmiana.JsDomPatch). So for every seed and update, with each build of Firmiana:
  - Firmiana's page (WASM; JavaScript dev and --optimize, the small programs with more flags and as .fmn too: JS, MORE) is whole;
  - it equals Elm's until the first update after which Elm's is not whole;
  - it equals the page of Elm with those two places repaired (repair below), always, the kept and moved nodes too (stamps): nothing
    else differs. (From Elm itself the nodes differ where B's old node looks the same as the lost one: counted as `same looks`.)
  - natively (--rc, ASan+UBSan, FMN_NO_POOL) the replay of the WASM run ends with 0 live objects and no report.
BROKEN: programs that show A or B, where Elm's page must be broken (else this file's claim is out of date)."""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
WS = os.path.dirname(REPO)
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "900"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g"]
BROKEN = ["KStale", "KLazyMove", "KLazyRoot"]
CASES = {"KFuzz": (1, 300, 40), "KStale": (1, 1, 1), "KLazyMove": (1, 1, 1), "KLazyRoot": (1, 1, 1), "KProto": (1, 100, 20)}     # first seed, seeds, native ones
STEPS = 8
# JavaScript builds: (flags, as .fmn)
JS = [("", False), ("--optimize", False)]
MORE = [("--debug", False), ("--dom-recover=on", False), ("--optimize --dom-recover=on", False), ("--debug --dom-recover=on", False), ("", True), ("--optimize", True)]


def sh(cmd, cwd, env=None):
    p = subprocess.run(CAP + cmd, cwd=cwd, env=env, capture_output=True)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def repair(js):
    """Elm's program with A and B repaired; the text of elm/virtual-dom as `elm make --optimize` links it."""
    def once(t, a, b):
        if t.count(a) != 1: raise ValueError("elm/virtual-dom's text changed: " + a.strip())
        return t.replace(a, b)
    if "var newMatch = undefined;" not in js:      # 1.0.0 and 1.0.1: newMatch and oldMatch are stale too; 1.0.2's text
        js = once(js, "\t\t// check if keys match\n", "\t\tvar newMatch = undefined;\n\t\tvar oldMatch = undefined;\n\n\t\t// check if keys match\n")
    js = once(js, "\t\tvar newMatch = undefined;\n", "\t\tvar newMatch = undefined, yNextKey = undefined, yNextNode = undefined;\n")
    m = re.search(r"\t\tif \(patchType === 1\)\n\t\t\{\n\t\t\t_VirtualDom_addDomNodes\(domNode, .*?\n.*?patch\.(\w+) = domNode;", js, re.S)
    if not m: raise ValueError("elm/virtual-dom's text changed: addDomNodesHelp")
    return once(js, "\t\t\t_VirtualDom_addDomNodes(domNode, vNode.", "\t\t\tpatch.%s = domNode; _VirtualDom_addDomNodes(domNode, vNode." % m.group(1))


def whole(i, s):
    return s["n"] == i and s["live"] == s["fresh"] and s["kids"][1:] == s["freshKids"][1:] and s["log"] == s["freshLog"]


def run_case(name, elm, home, work, wasm, first=None, count=None, native=None, steps=STEPS, js_builds=None, vdom=None):
    f0, c0, n0 = CASES[name]
    first, count, native = (a if a is not None else b for a, b in ((first, f0), (count, c0), (native, n0)))
    if js_builds is None: js_builds = JS + (MORE if name in BROKEN else [])
    d = os.path.join(work, name)
    de, df, dg, dt = (os.path.join(d, x) for x in ("elm", "fmn", "dotfmn", "trace"))
    for x in (de, df, dg):
        shutil.copytree(HERE, x, ignore=shutil.ignore_patterns("elm-stuff", "*.py", "*.mjs", "__pycache__"))
        if vdom:
            with open(os.path.join(x, "elm.json")) as f: j = json.load(f)
            j["dependencies"]["direct"]["elm/virtual-dom"] = vdom
            if vdom in ("1.0.0", "1.0.1"): j["dependencies"]["direct"]["elm/browser"] = "1.0.0"      # 1.0.2 needs elm/virtual-dom 1.0.2
            with open(os.path.join(x, "elm.json"), "w") as f: json.dump(j, f)
    for f in os.listdir(os.path.join(dg, "src")): os.rename(os.path.join(dg, "src", f), os.path.join(dg, "src", f[:-4] + ".fmn"))
    os.makedirs(dt)
    env = dict(os.environ, ELM_HOME=home)
    src, fuzz = "src/%s.elm" % name, ["node", "--max-old-space-size=3072", os.path.join(HERE, "fuzz.mjs")]
    span = [name, str(first), str(count), str(steps)]
    rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make", src, "--optimize", "--output=e.js"], de, env)
    if rc != 0: return False, "FAIL %s: elm0193 failed\n%s" % (name, (out + err)[-600:])
    with open(os.path.join(de, "e.js")) as f: js = f.read()
    try: fixed = repair(js)
    except ValueError as e: return False, "FAIL %s: %s" % (name, e)
    with open(os.path.join(de, "r.js"), "w") as f: f.write(fixed)

    def run(who, args):
        rc, out, err = sh(fuzz + args[:3] + span + args[3:], d)
        lines = [json.loads(l) for l in out.splitlines()]
        if rc != 0 or len(lines) != count: raise RuntimeError("%s run: exit %d, %d of %d seeds\n%s" % (who, rc, len(lines), count, err[-600:]))
        return lines

    def make(who, cwd, args):
        rc, out, err = sh([elm, "make"] + args, cwd, env)
        if rc != 0: raise RuntimeError("%s: make failed\n%s" % (who, (out + err)[-600:]))

    legs = []                                                     # (build, its lines)
    try:
        elm_lines, repaired = run("elm", ["elm", os.path.join(de, "e.js"), "-"]), run("repaired elm", ["elm", os.path.join(de, "r.js"), "-"])
        if wasm:
            make("wasm", df, [src, "--output=out/x.mjs"])
            legs.append(("wasm", run("wasm", ["wasm", os.path.join(df, "out", "x.mjs"), os.path.join(df, "out", "x.wasm"), dt])))
        for flags, fmn in js_builds:
            who, cwd = ("js %s%s" % (flags, " .fmn" if fmn else "")).rstrip(), dg if fmn else df
            make(who, cwd, [src[:-4] + (".fmn" if fmn else ".elm"), "--output=j.js"] + flags.split())
            legs.append((who, run(who, ["elm", os.path.join(cwd, "j.js"), "-"])))
    except RuntimeError as e: return False, "FAIL %s: %s" % (name, e)
    bad, updates, compared, broken, throws, looks = [], 0, 0, 0, 0, 0
    for e in elm_lines:
        e["whole"] = next((i for i, s in enumerate(e["steps"]) if not whole(i, s)), len(e["steps"]))      # updates before the first broken page
        compared += e["whole"]
        broken += 1 if e["whole"] != steps + 1 else 0
        throws += 1 if e.get("error") else 0
    for who, lines in legs:
        for e, r, f in zip(elm_lines, repaired, lines):
            tag = "%s: seed %d" % (who, f["seed"])
            if f.get("error") or f.get("stopCode") or f.get("stopError") or len(f["steps"]) != steps + 1:
                bad.append("%s: the program failed: %s" % (tag, f.get("error") or f.get("stopError") or f.get("stopCode")))
                continue
            for i, s in enumerate(f["steps"]):
                if who == legs[0][0]: updates += 1
                if not whole(i, s): bad.append("%s update %d: the page is not the view's\n  live  %s\n  fresh %s" % (tag, i, s["live"], s["fresh"])); break
            for i, s in enumerate(e["steps"][:e["whole"]]):
                if who == legs[0][0] and s["ids"] != f["steps"][i]["ids"]: looks += 1
                if dict(s, ids=0) != dict(f["steps"][i], ids=0): bad.append("%s update %d: not as Elm\n  fmn %s\n  elm   %s" % (tag, i, f["steps"][i]["live"], s["live"])); break
            if r.get("error") or r["steps"] != f["steps"]: bad.append("%s: not as Elm with A and B repaired %s" % (tag, r.get("error", "")))
    if name in BROKEN and broken == 0: bad.append("Elm's page is whole: see the note's list of Elm's broken cases")
    live0 = 0
    if native and wasm:
        rc, out, err = sh([elm, "make", src, "--output=xr.c", "--rc"], df, env)
        if rc == 0: rc, out, err = sh(["gcc", "-std=c99", "-ffp-contract=off", "-w", "-O1", "-DFMN_STATS", "-DFMN_NO_POOL"] + SAN + ["xr.c", "-o", "xr", "-lm"], df)
        if rc != 0: bad.append("--rc build failed: " + (out + err)[-600:])
        for f in legs[0][1][:native] if rc == 0 else []:
            renv = dict(os.environ, ASAN_OPTIONS="hard_rss_limit_mb=4096", FMN_TIME="0", FMN_DOM_TRACE="1",
                        FMN_FLAGS=json.dumps({"seed": f["seed"], "keys": f["keys"]}), FMN_DOM_EVENTS=os.path.join(dt, "%d.events" % f["seed"]))
            rc1, out, err = sh([os.path.join(df, "xr")], df, renv)
            m = re.search(r"^dom events: (\d+) replayed, (\d+) skipped", err, re.M)
            if rc1 != 0 or " live 0 " not in err or "runtime error" in err or "AddressSanitizer" in err or not m or int(m.group(1)) < steps or m.group(2) != "0":
                bad.append("native seed %d: exit %d, %s\n%s" % (f["seed"], rc1, m.group(0) if m else "no replay", err[-400:]))
            else: live0 += 1
    if bad: return False, "FAIL %s: %d problems\n  %s" % (name, len(bad), "\n  ".join(bad[:5]))
    return True, "ok   %s (%d sequences, %d pages whole, %d compared with Elm; Elm broken in %d sequences, %d with an exception; same looks %d; native replay %d%s; %s)" % (
        name, count, updates, compared, broken, throws, looks, live0, "" if wasm else " SKIP: needs WASI_SDK_PATH", ", ".join(who for who, _ in legs))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("--module", default="KFuzz")
    for k in ("first", "count", "native", "steps"): ap.add_argument("--" + k, type=int, default=STEPS if k == "steps" else None)
    ap.add_argument("--vdom"); ap.add_argument("--fmn", action="store_true"); ap.add_argument("--flags", action="append")
    a = ap.parse_args()
    builds = [(f, a.fmn) for f in (a.flags or [x for x, _ in JS])] if a.flags or a.fmn else None
    work = tempfile.mkdtemp(prefix="keyed.", dir=os.environ.get("TMPDIR"))
    try:
        ok, line = run_case(a.module, os.path.abspath(a.elm), a.elm_home, work, bool(os.environ.get("WASI_SDK_PATH")), a.first, a.count, a.native, a.steps, builds, a.vdom)
        print(line)
        return 0 if ok else 1
    finally: shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__": sys.exit(main())
