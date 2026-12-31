#!/usr/bin/env python3
"""measure.py -- build every program of programs.json (collect.py) with Elm 0.19.3 and Firmiana and compare what they do.

  python3 firmiana-tools/compat-measure/measure.py --ws FiccusDevel --elm ELM0193 --fmn PREFIX/bin/fmn --state DIR --out OUT
      [--only SUBSTRING,.. | --only-file FILE] [--every N] [--resume] [--keep] [--shard I/N --weights RESULTS.jsonl]
  python3 firmiana-tools/compat-measure/measure.py --join --out OUT

PREFIX holds share/firmiana/gui-native beside bin, so that a browser program builds natively as x.gui. Judged as
firmiana-tests/compat/run.py judges a case:
  js      Firmiana's index.html is Elm's byte for byte, or differs only as firmiana-tests/jsid_diff.py explains (then its page is
          also run in jsdom and the trace compared);
  page    the WebAssembly page (`make --output=w.html --target=wasm` of the same .elm files) gives Elm's trace under one
          scripted input (SCRIPT), driven by firmiana-tools/dom/drive.mjs;
  native  a worker or a static view builds and prints Elm's console lines or DOM; a browser program is built as .gui only.
A program whose flags are not () is given a sample value made from Elm's flags decoder (flags.py), the same one everywhere;
a Browser.application gets a URL (it cannot start on about:blank).
A program that (as Elm's output shows) reaches ports, elm/http or kernel code of a package other than elm/* and linear-algebra
has no page or native result. Compiled programs and pages run without network (unshare -n) under a memory cap.
One line of JSON per program is appended to OUT/results.jsonl; --resume skips the programs that have one.
--shard I/N measures the I-th of N parts (whole packages, which share elm-stuff; the parts take about the same time by the
seconds in --weights) with its own work folder, TMPDIR, package home and results file OUT/shard-I.jsonl; --join puts the shard
files into results.jsonl."""

import argparse, glob, json, os, re, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(REPO, "firmiana-tests"))
import jsid_diff      # noqa: E402
sys.path.insert(0, HERE)
import compare        # noqa: E402
import flags          # noqa: E402

KEY = lambda key: {"class": "KeyboardEvent", "init": {"key": key}}
CLICKS = ["button", "button:nth-of-type(2)", "input[type=checkbox]", "input[type=radio]"]
SCRIPT = {"until": 1500, "blobUrls": True, "events":
          [[100 + 50 * i, "click", s] for i, s in enumerate(CLICKS)]
          + [[320, "input", "input:not([type=file]):not([type=checkbox]):not([type=radio])", {"set": {"value": "abc"}, "class": "InputEvent"}],
             [380, "input", "textarea", {"set": {"value": "hello"}, "class": "InputEvent"}],
             [440, "change", "select", {}],
             [500, "keydown", "document", KEY("ArrowRight")], [560, "keyup", "document", KEY("ArrowRight")],
             [620, "keydown", "document", KEY(" ")], [680, "keyup", "document", KEY(" ")],
             [740, "click", "button:last-of-type"], [800, "click", "svg"], [860, "click", "div div"],
             [920, "mousedown", "body", {"class": "MouseEvent", "init": {"clientX": 40, "clientY": 30}}],
             [980, "mousemove", "body", {"class": "MouseEvent", "init": {"clientX": 90, "clientY": 60}}],
             [1040, "mouseup", "body", {"class": "MouseEvent", "init": {"clientX": 90, "clientY": 60}}],
             [1100, "click", "button"]]}

ELM_KERNELS = set("List Utils Basics JsArray Debug String Char Platform Scheduler Process Time Json VirtualDom Browser Bytes Url "
                  "Parser Regex Http File Bitwise MJS Debugger".split())


class Run:
    def __init__(self, a):
        self.elm, self.fmn = os.path.abspath(a.elm), os.path.abspath(a.fmn)
        state, part = os.path.abspath(a.state), "-" + a.shard.split("/")[0] if a.shard else ""
        home = os.path.join(state, "home" + part, "0.19.3")
        if part and not os.path.isdir(home):                     # each shard its own package cache and lock
            shutil.copytree(os.path.join(state, "home", "0.19.3"), home)
        tmp = os.path.join(state, "tmp" + part)
        os.makedirs(tmp, exist_ok=True)
        self.env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home, TMPDIR=tmp)
        for name in ("FIRMIANA_DOM_RECOVER", "FIRMIANA_HOME_SEED", "FMN_TIME", "FMN_FLAGS", "FMN_FLAGS_FILE"): self.env.pop(name, None)
        self.tamper = None                                       # selftest.py: (target, "before" or "after", project, out)

    def sh(self, cmd, cwd, secs, isolated=False, mem="10G"):
        """(exit status or None on timeout, stdout, stderr)"""
        full = ["systemd-run", "--user", "--scope", "--quiet", "-p", "MemoryMax=" + mem, "-p", "MemorySwapMax=0", "--",
                "timeout", "-k", "5", str(secs)] + (["unshare", "-r", "-n"] if isolated else []) + cmd
        p = subprocess.run(full, cwd=cwd, env=self.env, capture_output=True, stdin=subprocess.DEVNULL)
        dec = lambda b: b.decode("utf-8", errors="replace")
        return (None if p.returncode == 124 else p.returncode), dec(p.stdout), dec(p.stderr)

    def drive(self, html, out, given=None):
        if given is not None: html = flags.give(html, given)
        rc, got, err = self.sh(["node", "--max-old-space-size=2048", DRIVE, "page", html, "-", os.path.join(out, "script.json")],
                               out, 120, isolated=True, mem="4G")
        return rc, compare.trace(got) if rc == 0 else got, err


def title(text):
    """an error report cut to its first lines, with the C compiler's first error when there is one"""
    first = re.search(r"^.*\berror: .*$", text, re.M)
    text = text[text.find("-- "):] if "-- " in text else text.strip()
    return (first.group(0) + "\n" if first else "") + text[:700]


def features(html):
    f = []
    if re.search(r"= _Platform_(outgoing|incoming)Port\(\s*'", html): f.append("ports")
    if "var _Http_toTask" in html or "function _Http_" in html: f.append("http")
    if "function _File_" in html or "var _File_" in html: f.append("file")
    names = set(re.findall(r"^(?:function|var) _([A-Za-z]+)_\w+", html, re.M))
    f += ["kernel:" + n for n in sorted(names - ELM_KERNELS)]
    if re.search(r"^var \$elm\$browser\$Browser\$(element|sandbox|document|application) =|^var \$elm\$browser\$Browser\$sandbox =", html, re.M):
        kind = "browser"
    elif "{'init':_VirtualDom_init(" in html: kind = "static"
    elif re.search(r"^var \$elm\$core\$Platform\$worker =", html, re.M): kind = "worker"
    else: kind = "static" if "_VirtualDom_init(" in html else "other"
    return kind, f


def js_kinds(elm, fjs):
    a, b = open(elm, errors="replace").read(), open(fjs, errors="replace").read()
    kinds = []
    for mark, name in (("_VirtualDom_fmnProp", "setter guards"), ("$loop$step", "closure in tail loop"), ("/^_self$/i", "target=_self"),
                       ("<\\!--", "script escape"), ("<\\/script", "script escape"), ("if (xNext && yNext && xNextKey", "keyed repair"),
                       ("_VirtualDom_addDomNodesHelp", "lazy repair"),
                       ("_Firmiana_programPorts", "ports of each program")):
        if name == "lazy repair":
            pat = re.compile(r"patch\.\w+ = domNode;\n\t\t\t_VirtualDom_addDomNodes\(domNode, vNode\.")
            if pat.search(b) and not pat.search(a): kinds.append(name)      # the line Firmiana adds (jsid_diff.DOM_REPAIRS)
        elif mark in b and mark not in a and name not in kinds: kinds.append(name)
    return kinds


def console(trace):
    return [o[2] for o in json.loads(trace)["outs"] if o[1] == "console" and not o[2].startswith("Compiled in DEV mode")]


def add_module_line(path):
    """Elm 0.19.3 wants a module line; elm-lang.org's examples and many older programs have none. Elm and Firmiana get the same file."""
    text = open(path, encoding="utf-8", errors="replace").read()
    if re.search(r"^(port |effect )?module\s", text, re.M): return False
    head = "port module" if re.search(r"^port \w", text, re.M) else "module"
    with open(path, "w", encoding="utf-8") as f: f.write("%s Main exposing (..)\n%s" % (head, text))
    return True


def measure(run, prog, tree, out, r):
    proj = os.path.normpath(os.path.join(tree, prog["project"]))
    entry = prog["entry"]
    if add_module_line(os.path.join(proj, entry)): r["added_module_line"] = True
    with open(os.path.join(out, "script.json"), "w") as f: json.dump(SCRIPT, f)

    ehtml, fjs, whtml = (os.path.join(out, n) for n in ("elm.html", "fjs.html", "w.html"))
    rc, o, e = run.sh([run.elm, "make", entry, "--output=" + ehtml, "--report=json"], proj, 600)
    if rc != 0 or not os.path.exists(ehtml):
        try:
            j = json.loads(e[e.index("{"):])
            if j["type"] == "compile-errors":
                p = j["errors"][0]["problems"][0]
                r["elm"], r["elm_msg"] = "compile", p["title"]
            else:
                r["elm"], r["elm_msg"] = "project", j.get("title", "")
        except Exception:
            r["elm"], r["elm_msg"] = "other", (e or o)[-400:] or "exit %s" % rc
        return
    r["elm"] = "ok"
    html = open(ehtml, errors="replace").read()
    r["kind"], r["feats"] = features(html)
    feats = r["feats"]
    offline = [x for x in feats if x == "ports" or x == "http" or x.startswith("kernel:")]
    script = SCRIPT
    if r["kind"] == "browser":
        r["browser"] = flags.browser_kinds(html)
        if "application" in r["browser"]:                        # Browser.application cannot start on about:blank
            script = dict(SCRIPT, url="http://localhost/")
            with open(os.path.join(out, "script.json"), "w") as f: json.dump(script, f)
    candidates, chosen = [], [None]                              # the flags: samples to try, and the one that Elm's page took
    if r["kind"] in ("browser", "worker") and not offline:
        candidates, why = flags.samples(run, ehtml, out)
        if candidates is None: r["flags_err"], candidates = why, []

    tamper = run.tamper or (lambda *_: None)

    # JavaScript
    rc, o, e = run.sh([run.fmn, "make", entry, "--output=" + fjs], proj, 600)
    tamper("js", "after", proj, out)
    trace = None

    def elm_trace():
        for given in ([chosen[0]] if chosen[0] is not None else candidates or [None]):
            rc, got, err = run.drive(ehtml, out, given)
            if rc == 0:
                chosen[0] = given
                r.pop("elm_trace_err", None)
                if given is not None: r["flags"] = given
                return got
            r["elm_trace_err"] = "exit %s: %s" % (rc, err[-400:])
            if given is not None: r["flags_refused"] = given
        return None

    if rc != 0 or not os.path.exists(fjs):
        r["js"], r["js_msg"] = "build-fail", title(e or o)
    elif open(ehtml, "rb").read() == open(fjs, "rb").read():
        r["js"] = "identical"
    else:
        why = jsid_diff.unexplained(compare.unbroken(ehtml, out), compare.unbroken(fjs, out))
        r["js"] = "listed" if why is None else "other"
        r["js_kinds"] = js_kinds(ehtml, fjs)
        if why: r["js_msg"] = why
        if not offline:
            trace = elm_trace()
            if trace is not None:
                rc, got, err = run.drive(fjs, out, chosen[0])
                r["jstrace"] = "same" if rc == 0 and got == trace else "differs"
    if offline:
        r["page"] = r["native"] = "n/a"
        r["na"] = offline
        return

    # WebAssembly page
    if trace is None: trace = elm_trace()
    if trace is not None:
        t = json.loads(trace)
        r["snaps"] = len(t["snaps"])
    tamper("page", "before", proj, out)
    rc, o, e = run.sh([run.fmn, "make", entry, "--output=" + whtml, "--target=wasm"], proj, 900)
    tamper("page", "after", proj, out)
    if rc != 0 or not os.path.exists(whtml):
        r["page"], r["page_msg"] = "build-fail", "exit %s\n%s" % (rc, title(e or o))
    elif trace is None:
        r["page"] = "built, Elm's page does not run in jsdom"
    else:
        rc, got, err = run.drive(whtml, out, chosen[0])
        if rc == 0 and got == trace: r["page"] = "same"
        else:
            again = elm_trace()
            if again != trace: r["page"] = "Elm's trace is not stable"
            else:
                r["page"], r["page_msg"] = "differs", "exit %s %s" % (rc, err[-500:])
                for n, v in (("elm.trace", trace), ("wasm.trace", got)):
                    with open(os.path.join(out, n), "w") as f: f.write(v)

    # native
    kind = r["kind"]
    exe = os.path.join(out, "prog.gui" if kind == "browser" else "prog")
    tamper("native", "before", proj, out)
    rc, o, e = run.sh([run.fmn, "make", entry, "--output=" + exe], proj, 900)
    tamper("native", "after", proj, out)
    if rc != 0 or not os.path.exists(exe):
        r["native"], r["native_msg"] = "build-fail", "exit %s\n%s" % (rc, title(e or o))
    elif kind == "browser":
        r["native"] = "built (gui, not run)"
    elif trace is None:
        r["native"] = "built, nothing to compare with"
    else:
        setting = [] if chosen[0] is None else ["FMN_FLAGS=" + chosen[0]]
        rc, o, e = run.sh(["env"] + setting + [exe], out, 30, isolated=True, mem="4G")
        if kind == "worker":
            got, want = (e + o).splitlines(), console(trace)
            if rc is not None and got != want:        # timers: both again on one virtual clock, Elm's run long enough to end
                with open(os.path.join(out, "script.json"), "w") as f: json.dump(dict(script, until=600000), f)
                long = elm_trace()
                rc, o, e = run.sh(["env", "FMN_TIME=1700000000000"] + setting + [exe], out, 30, isolated=True, mem="4G")
                if long is not None: got, want = (e + o).splitlines(), console(long)
        else:
            snap = json.loads(trace)["snaps"][-1][1]          # "[title, url] body [controls]"; the body may hold blank lines
            body = snap[json.JSONDecoder().raw_decode(snap)[1]:]
            got, want = o.strip(), re.sub(r" \[[^\n]*\]$", "", body).strip()
            if got != want: got, want = compare.dom_text(got, want)
        r["native_out"] = len(want)
        if rc is None:
            r["native"] = "runs on (timer), not compared" if kind == "worker" else "timeout"
        elif rc == 0 and got == want: r["native"] = "same"
        else:
            r["native"], r["native_msg"] = "differs", "exit %s\n--- firmiana\n%.600r\n--- elm\n%.600r\n%s" % (rc, got, want, e[-300:])


def copy_tree(src, dst):
    """the .elm, .json and .js files of a project (and of the package it is an example of)"""
    for base, dirs, files in os.walk(src):
        dirs[:] = [d for d in dirs if d not in ("elm-stuff", "node_modules", ".git")]
        rel = os.path.relpath(base, src)
        for f in files:
            if not (f.endswith(".elm") or f == "elm.json" or (f.endswith(".js") and os.sep + "Kernel" in os.sep + rel)): continue
            os.makedirs(os.path.join(dst, rel), exist_ok=True)
            shutil.copyfile(os.path.join(base, f), os.path.join(dst, rel, f))
    # an application elm.json of an older 0.19.x is read by elm 0.19.3 only with its own version
    for base, _, files in os.walk(dst):
        if "elm.json" in files:
            p = os.path.join(base, "elm.json")
            text = open(p, errors="replace").read()
            if re.search(r'"type"\s*:\s*"application"', text):
                new = re.sub(r'("elm-version"\s*:\s*")0\.19\.[0-2](")', r"\g<1>0.19.3\2", text)
                if new != text:
                    with open(p, "w") as f: f.write(new)


def read_lines(path):
    """the results of a .jsonl file; a line cut short by a stopped run is not one"""
    out = []
    if os.path.exists(path):
        for l in open(path):
            try: out.append(json.loads(l))
            except ValueError: pass
    return out


def shard_files(out_dir):
    return sorted(glob.glob(os.path.join(out_dir, "shard-*.jsonl")))


def shard(programs, secs, i, n):
    """part i (from 1) of n: whole packages, the longest first to the part with the least time so far"""
    groups = {}
    for p in programs: groups.setdefault(p["root"], []).append(p)
    default = sorted(secs.values())[len(secs) // 2] if secs else 1
    weight = {r: sum(secs.get(p["id"], default) for p in g) for r, g in groups.items()}
    load, mine = [0] * n, set()
    for r in sorted(groups, key=lambda r: (-weight[r], r)):
        k = load.index(min(load))
        load[k] += weight[r]
        if k == i - 1: mine.add(r)
    return [p for p in programs if p["root"] in mine]


def join(out_dir):
    results = os.path.join(out_dir, "results.jsonl")
    by_id = {l["id"]: l for f in [results] + shard_files(out_dir) for l in read_lines(f)}
    order = [p["id"] for p in json.load(open(os.path.join(out_dir, "programs.json")))]
    with open(results + ".new", "w") as f:
        f.writelines(json.dumps(by_id[i]) + "\n" for i in order if i in by_id)
    os.replace(results + ".new", results)
    for f in shard_files(out_dir): os.remove(f)
    print("joined: %d of %d programs" % (sum(i in by_id for i in order), len(order)))


def main():
    ap = argparse.ArgumentParser()
    for a in ("--ws", "--elm", "--fmn", "--state"): ap.add_argument(a)
    ap.add_argument("--out", required=True)
    ap.add_argument("--shard"); ap.add_argument("--weights"); ap.add_argument("--join", action="store_true")
    ap.add_argument("--only"); ap.add_argument("--only-file"); ap.add_argument("--every", type=int)
    ap.add_argument("--resume", action="store_true"); ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    if a.join: return join(os.path.abspath(a.out))
    if not (a.ws and a.elm and a.fmn and a.state): ap.error("--ws, --elm, --fmn and --state are needed")
    out_dir, state, ws = (os.path.abspath(x) for x in (a.out, a.state, a.ws))
    programs = json.load(open(os.path.join(out_dir, "programs.json")))
    results = os.path.join(out_dir, "results.jsonl")
    part = ""
    if a.shard:
        if not a.resume: ap.error("--shard goes with --resume")
        part = "-" + a.shard.split("/")[0]
    if a.only: programs = [p for p in programs if any(s in p["id"] for s in a.only.split(","))]
    if a.only_file:
        want = set(open(a.only_file).read().split())
        programs = [p for p in programs if p["id"] in want]
    if a.every: programs = programs[::a.every]
    if a.shard:
        secs = {l["id"]: l["secs"] for l in read_lines(a.weights)} if a.weights else {}
        programs = shard(programs, secs, *map(int, a.shard.split("/")))
    done = set()
    if a.resume:
        done = {l["id"] for f in [results] + shard_files(out_dir) for l in read_lines(f)}
        if a.shard: results = os.path.join(out_dir, "shard%s.jsonl" % part)
    elif os.path.exists(results):                        # a new result replaces the old one of the same program
        ids = {p["id"] for p in programs}
        lines = read_lines(results)
        with open(results, "w") as f:
            f.writelines(json.dumps(l) + "\n" for l in lines if l["id"] not in ids)
    todo = [p for p in programs if p["id"] not in done]
    for p in todo:                                   # collect.py writes roots relative to FiccusDevel, or to the state directory
        p["root"] = os.path.join(state, p["root"][3:]) if p["root"].startswith("$S/") else os.path.join(ws, p["root"])
    run = Run(a)
    work = os.path.join(state, "work" + part)
    shutil.rmtree(work, ignore_errors=True)
    tree = root = None
    for i, p in enumerate(todo):
        if p["root"] != root:                            # one copy for all the programs of a package: elm-stuff is reused
            if tree and not a.keep: shutil.rmtree(tree, ignore_errors=True)
            root, tree = p["root"], os.path.join(work, "tree%d" % i)
            copy_tree(root, tree)
        out = os.path.join(work, "out%d" % i)
        os.makedirs(out)
        r = {"id": p["id"], "set": p["set"]}
        t0 = time.time()
        try: measure(run, p, tree, out, r)
        except Exception as ex: r["harness_error"] = "%s: %s" % (type(ex).__name__, ex)
        r["secs"] = round(time.time() - t0, 1)
        line = json.dumps(r).replace(state, "$S").replace(ws + os.sep, "")
        line = line.replace(os.path.expanduser("~") + os.sep, "~/")           # no home directory in the results
        with open(results, "a") as f: f.write(line + "\n")
        print("%d/%d %s elm=%s js=%s page=%s native=%s %ss" % (i + 1, len(todo), p["id"], r.get("elm"), r.get("js"), r.get("page"),
                                                              r.get("native"), r["secs"]), flush=True)
        if a.keep: continue
        if "differs" in (r.get("page"), r.get("native"), r.get("jstrace")) or r.get("js") == "other":     # kept to be read
            kept = os.path.join(state, "differs", re.sub(r"[^A-Za-z0-9._-]+", "_", p["id"]))
            shutil.rmtree(kept, ignore_errors=True)
            os.makedirs(os.path.dirname(kept), exist_ok=True)
            os.rename(out, kept)
        shutil.rmtree(out, ignore_errors=True)


if __name__ == "__main__":
    main()
