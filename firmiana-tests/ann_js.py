#!/usr/bin/env python3
"""ann_js.py -- how much of Firmiana's JavaScript equals Elm 0.19.3's, over corpus/apps and corpus/pkgs (ANN-js).

Applications: every module with a `main`, dev and --optimize.
Packages: a package makes no JavaScript by itself. For each one that Elm accepts, a small application is generated whose
source is the package's src plus a module that mentions every exposed value and constructor (from Elm's own docs.json),
so all of the exposed API and what it reaches is in the output. Packages with kernel code or effect modules cannot be
application source; they are used as a dependency instead (the cached version).

Nothing is downloaded: dependencies come from the elm homes of the workspace, and the proxy variables point nowhere.

  ann_js.py [--firmiana bin/elmficHead] [--elm bin/elm0193] [--jobs 4] [--work DIR] [--only TEXT] [--limit N]
  ann_js.py --summary --work DIR

Results go to WORK/results.jsonl (a second run skips what is there); both outputs of a differing case to WORK/diffs/.
"""
import argparse, collections, glob, json, os, queue, re, shutil, subprocess, sys, threading, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
W = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(W, "elmdiff"))
import jsid_diff      # noqa: E402
import elmdiff        # noqa: E402

MODES = [("dev", []), ("optimize", ["--optimize"])]
HOMES = ["elm-home-difftest", "elm-home-difftest-apps"]
TIMEOUT = 300


def vt(s):
    return tuple(int(x) for x in s.split("."))


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


# ------------------------------------------------------------ elm homes


def base_home(work):
    """one elm home with every package of the workspace's homes"""
    base = os.path.join(work, "home-base")
    if os.path.exists(base + ".done"):
        return base
    shutil.rmtree(base, ignore_errors=True)
    os.makedirs(base)
    sources = [os.path.join(W, h, "0.19.3") for h in HOMES] + [os.path.expanduser("~/.elm/0.19.3")]
    subprocess.run(["cp", "-r", "--reflink=auto", sources[0], base + "/"], check=True)
    for s in sources[1:]:
        for d in glob.glob(s + "/packages/*/*/*"):
            dst = os.path.join(base, "0.19.3", os.path.relpath(d, s))
            if os.path.isdir(d) and os.path.isdir(d + "/src") and not os.path.exists(dst):
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                subprocess.run(["cp", "-r", "--reflink=auto", d, dst], check=True)
    for f in glob.glob(base + "/0.19.3/packages/*/*/*/artifacts-firmiana.dat"):
        os.remove(f)
    open(base + ".done", "w").close()
    return base


def cached_versions(base):
    have = collections.defaultdict(list)
    for d in glob.glob(base + "/0.19.3/packages/*/*/*"):
        if os.path.isdir(d + "/src") and os.path.exists(d + "/elm.json"):
            parts = d.split(os.sep)
            have["%s/%s" % (parts[-3], parts[-2])].append(parts[-1])
    for v in have.values():
        v.sort(key=vt, reverse=True)
    return have


# ------------------------------------------------------------ dependency solving (cached versions only)


def solve(wanted, base, have):
    """wanted: [(name, lo, hi)] -> {name: version} closed under dependencies, or None"""
    def go(todo, chosen):
        if not todo:
            return chosen
        (name, lo, hi), rest = todo[0], todo[1:]
        if name in chosen:
            return go(rest, chosen) if lo <= vt(chosen[name]) < hi else None
        for v in have.get(name, [])[:6]:
            if not lo <= vt(v) < hi:
                continue
            budget[0] -= 1
            if budget[0] < 0:
                return None
            deps = load("%s/0.19.3/packages/%s/%s/elm.json" % (base, name, v)).get("dependencies", {})
            r = go(rest + [constraint(n, c) for n, c in deps.items()], dict(chosen, **{name: v}))
            if r is not None:
                return r
        return None
    budget = [2000]
    return go(wanted, {})


def constraint(name, text):
    """"1.0.0 <= v < 2.0.0" -> (name, (1,0,0), (2,0,0)), the upper bound exclusive"""
    m = re.match(r"\s*([\d.]+)\s*(<=?)\s*v\s*(<=?)\s*([\d.]+)", text)
    lo, hi = vt(m.group(1)), vt(m.group(4))
    if m.group(2) == "<":
        lo = (lo[0], lo[1], lo[2] + 1)
    if m.group(3) == "<=":
        hi = (hi[0], hi[1], hi[2] + 1)
    return (name, lo, hi)


def pin(version):
    v = vt(version)
    return "%s <= v < %d.%d.%d" % (version, v[0], v[1], v[2] + 1)


# ------------------------------------------------------------ running


class Runner:
    def __init__(self, a):
        self.elm, self.firmiana, self.work = os.path.abspath(a.elm), os.path.abspath(a.firmiana), a.work
        self.base = base_home(a.work)
        self.have = cached_versions(self.base)
        self.slots = queue.Queue()
        for i in range(a.jobs):
            homes = {}
            for who in ("elm", "firmiana"):
                h = os.path.join(a.work, "home-%s-%d" % (who, i))
                if not os.path.exists(h):
                    subprocess.run(["cp", "-r", "--reflink=auto", self.base, h], check=True)
                homes[who] = h
            self.slots.put((i, homes))

    def compile(self, who, homes, cwd, args):
        """(status, title); a crash is tried once more, since the compilers have rare ones that do not repeat"""
        st = self.compile_once(who, homes, cwd, args)
        return self.compile_once(who, homes, cwd, args) if st[0] == "crash" else st

    def compile_once(self, who, homes, cwd, args):
        env = dict(os.environ, ELM_HOME=homes[who], FIRMIANA_HOME=homes[who])
        for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"):
            env[k] = "http://127.0.0.1:9"
        shutil.rmtree(os.path.join(cwd, "elm-stuff"), ignore_errors=True)
        r = elmdiff.run([self.elm if who == "elm" else self.firmiana], ["make"] + args + ["--report=json"], cwd, env, TIMEOUT)
        js = elmdiff.parse_json(r["err"], r["out"]) if r["rc"] else None
        status = "ok" if r["rc"] == 0 else "timeout" if r["timeout"] else "fail" if js else "crash"
        title = elmdiff.first_title(js) if status == "fail" else (r["err"][-300:] if status == "crash" else "")
        return status, title

    def compare(self, rec, homes, cwd, entry, label):
        """compile entry with both in both modes into rec['modes']"""
        rec["modes"] = {}
        for mode, flags in MODES:
            out, st = {}, {}
            for who in ("elm", "firmiana"):
                path = os.path.join(cwd, who + ".js")
                if os.path.exists(path):
                    os.remove(path)
                st[who] = self.compile(who, homes, cwd, [entry, "--output=" + path] + flags)
                out[who] = path
            m = {"elm": st["elm"], "firmiana": st["firmiana"]}
            if st["elm"][0] == "ok" and st["firmiana"][0] == "ok":
                a, b = (open(out[w], "rb").read() for w in ("elm", "firmiana"))
                m["bytes"] = len(a)
                if a == b:
                    m["result"] = "identical"
                else:
                    other = jsid_diff.unexplained(out["elm"], out["firmiana"])
                    m["result"] = "intended" if other is None else "other"
                    m["why"] = causes(out["elm"], out["firmiana"]) if other is None else other
                    d = os.path.join(self.work, "diffs", re.sub(r"[^A-Za-z0-9._-]+", "_", label + "_" + mode))
                    os.makedirs(d, exist_ok=True)
                    for w in ("elm", "firmiana"):
                        shutil.copy(out[w], d)
            elif st["elm"][0] == "ok":
                m["result"] = "firmiana-refuses"
            elif st["firmiana"][0] == "ok":
                m["result"] = "only-firmiana-accepts"
            else:
                m["result"] = "both-refuse"
            rec["modes"][mode] = m

    # -------------------------------------------------------- one package

    def package(self, name, src):
        slot, homes = self.slots.get()
        top = os.path.join(self.work, "w%d" % slot)
        rec = {"kind": "pkg", "name": name}
        try:
            shutil.rmtree(top, ignore_errors=True)
            pkg = os.path.join(top, "pkg")
            shutil.copytree(src, pkg, ignore=shutil.ignore_patterns("elm-stuff", "node_modules", ".git", "tests", "examples", "example"))
            outline = load(pkg + "/elm.json")
            if outline.get("type") != "package":
                rec["skip"] = "not a package"
                return rec
            if not outline.get("exposed-modules"):
                rec["skip"] = "no exposed modules"
                return rec
            # offline: test-dependencies go (not needed to build), and each dependency is pinned to a cached version
            deps = outline.get("dependencies", {})
            chosen = solve([constraint(n, c) for n, c in deps.items()], self.base, self.have)
            if chosen is None:
                rec["skip"] = "dependency not cached"
                return rec
            with open(pkg + "/elm.json", "w") as f:
                json.dump(dict(outline, **{"elm-version": "0.19.0 <= v < 0.20.0", "test-dependencies": {},
                                           "dependencies": {n: pin(chosen[n]) for n in deps}}), f)
            rec["elm"] = self.compile("elm", homes, pkg, [])
            rec["firmiana"] = self.compile("firmiana", homes, pkg, [])
            if rec["elm"][0] != "ok":
                return rec
            docs = os.path.join(top, "docs.json")
            st = self.compile("elm", homes, pkg, ["--docs=" + docs])
            if st[0] != "ok":
                rec["skip"] = "no docs: " + st[1][:80]
                return rec
            app = os.path.join(top, "app")
            api, drop = load(docs), set()
            while True:
                why = self.harness(app, pkg, outline, api, rec, drop)
                if why:
                    rec["skip"] = why
                    return rec
                # docs.json does not say which record aliases have a constructor: leave out those Elm does not find
                more = self.unknown_names(homes, app) - drop
                if not more:
                    break
                drop |= more
                shutil.rmtree(app)
            self.compare(rec, homes, app, "harness/AnnHarnessMain.elm", "pkg_" + name)
            return rec
        except Exception as e:      # recorded, never silently dropped
            rec["skip"] = "script error: %r" % e
            return rec
        finally:
            self.slots.put((slot, homes))

    def unknown_names(self, homes, app):
        env = dict(os.environ, ELM_HOME=homes["elm"])
        for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"):
            env[k] = "http://127.0.0.1:9"
        shutil.rmtree(app + "/elm-stuff", ignore_errors=True)
        r = elmdiff.run([self.elm], ["make", "harness/AnnHarnessMain.elm", "--output=/dev/null", "--report=json"], app, env, TIMEOUT)
        js = elmdiff.parse_json(r["err"], r["out"]) if r["rc"] else None
        found = set()
        for e in (js or {}).get("errors", []):
            for p in e.get("problems", []):
                if p.get("title") == "NAMING ERROR":
                    text = "".join(m if isinstance(m, str) else m.get("string", "") for m in p.get("message", []))
                    found |= set(re.findall(r"cannot find a `([\w.]+)` variant", text))
        return found

    def harness(self, app, pkg, outline, docs, rec, drop):
        kernel = bool(glob.glob(pkg + "/src/Elm/Kernel/*.js")) or any(
            open(f, encoding="utf-8", errors="replace").read().lstrip().startswith("effect module")
            for f in glob.glob(pkg + "/src/**/*.elm", recursive=True))
        wanted = [constraint(n, c) for n, c in outline.get("dependencies", {}).items()]
        if kernel:
            name = outline["name"]
            if outline["version"] not in self.have.get(name, []):
                return "kernel package, version not cached"
            v = vt(outline["version"])
            wanted = [(name, v, (v[0], v[1], v[2] + 1))]
            rec["as_dependency"] = True
        direct = {w[0] for w in wanted}
        for n in ("elm/core", "elm/json"):
            if n not in direct:
                wanted.append((n, (1, 0, 0), (2, 0, 0)))
                direct.add(n)
        chosen = solve(wanted, self.base, self.have)
        if chosen is None:
            return "dependency not cached"
        os.makedirs(app + "/harness")
        if not kernel:
            shutil.copytree(pkg + "/src", app + "/src")
        with open(app + "/elm.json", "w") as f:
            json.dump({"type": "application", "source-directories": ["harness"] if kernel else ["src", "harness"],
                       "elm-version": "0.19.3",
                       "dependencies": {"direct": {n: v for n, v in chosen.items() if n in direct},
                                        "indirect": {n: v for n, v in chosen.items() if n not in direct}},
                       "test-dependencies": {"direct": {}, "indirect": {}}}, f)
        refs = []
        for m in docs:
            names = [v["name"] for v in m["values"]]
            names += [c[0] for u in m["unions"] for c in u["cases"]]
            names += [x["name"] for x in m["aliases"] if x["type"].startswith("{") and "|" not in x["type"].split(":")[0]]
            refs += ["%s.%s" % (m["name"], n) for n in names]
        refs = [r for r in refs if r not in drop]
        rec["refs"] = len(refs)
        chunks = [refs[i:i + 40] for i in range(0, len(refs), 40)]
        text = "module AnnHarnessMain exposing (main)\n\nimport Platform\n"
        text += "".join("import %s\n" % m["name"] for m in docs if m["name"] != "Platform")
        text += "\n\nmain : Program () () ()\nmain =\n    let\n"
        text += "".join("        _ =\n            use%d ()\n" % i for i in range(len(chunks))) or "        _ =\n            ()\n"
        text += ("    in\n    Platform.worker\n        { init = \\_ -> ( (), Cmd.none )\n"
                 "        , update = \\_ m -> ( m, Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")
        for i, c in enumerate(chunks):
            text += "\n\nuse%d () =\n    let\n" % i + "".join("        _ =\n            %s\n" % r for r in c) + "    in\n    ()\n"
        with open(app + "/harness/AnnHarnessMain.elm", "w") as f:
            f.write(text)
        return None

    # -------------------------------------------------------- one application entry

    def application(self, name, src, entry):
        slot, homes = self.slots.get()
        top = os.path.join(self.work, "w%d" % slot)
        rec = {"kind": "app", "name": "%s/%s" % (name, entry)}
        try:
            shutil.rmtree(top, ignore_errors=True)
            app = os.path.join(top, "app")
            shutil.copytree(src, app, ignore=shutil.ignore_patterns("elm-stuff", "node_modules", ".git"))
            j = load(app + "/elm.json")
            j["elm-version"] = "0.19.3"      # as elmdiff patches it
            with open(app + "/elm.json", "w") as f:
                json.dump(j, f)
            self.compare(rec, homes, app, entry, "app_" + rec["name"])
            return rec
        except Exception as e:
            rec["skip"] = "script error: %r" % e
            return rec
        finally:
            self.slots.put((slot, homes))


def causes(elm, firmiana):
    """which of the intended deviations are in a pair that jsid_diff explains"""
    b = open(firmiana, encoding="utf-8", errors="replace").read()
    a = open(elm, encoding="utf-8", errors="replace").read()
    found = []
    if b.count("$loop$step") > a.count("$loop$step"):
        found.append("tail-loop closure")
    if jsid_diff.SELF_NEW in b and jsid_diff.SELF_NEW not in a:
        found.append("target=_self link")
    if "_VirtualDom_fmn" in b:
        found.append("DOM setter guards")
    return " + ".join(found) or "blank lines"


# ------------------------------------------------------------ summary


def verdict(rec):
    """one result for a compared program: the worst of its two modes"""
    order = ["firmiana-refuses", "other", "only-firmiana-accepts", "intended", "identical", "both-refuse"]
    return min((m["result"] for m in rec["modes"].values()), key=order.index)


def summary(path):
    recs = [json.loads(l) for l in open(path)]
    for kind in ("app", "pkg"):
        rs = [r for r in recs if r["kind"] == kind]
        cmp_ = [r for r in rs if "modes" in r]
        print("== %s: %d, compared %d" % (kind, len(rs), len(cmp_)))
        for k, n in collections.Counter(verdict(r) for r in cmp_).most_common():
            print("  %-20s %d" % (k, n))
        for mode, _ in MODES:
            print("  %s: %s" % (mode, dict(collections.Counter(r["modes"][mode]["result"] for r in cmp_ if mode in r["modes"]))))
        print("  intended, by cause (programs): %s" % dict(collections.Counter(
            " | ".join(sorted({m["why"] for m in r["modes"].values() if m["result"] == "intended"}))
            for r in cmp_ if verdict(r) == "intended")))
        print("  skipped: %s" % dict(collections.Counter(r["skip"][:40] for r in rs if "skip" in r)))
        if kind == "pkg":
            v = [r for r in rs if "elm" in r]
            print("  package check (elm, fmn): %s" % dict(collections.Counter((r["elm"][0], r["firmiana"][0]) for r in v)))
            print("  elm refuses, by title: %s" % dict(collections.Counter(r["elm"][1][:50] for r in v if r["elm"][0] != "ok")))
            for r in v:
                if (r["elm"][0] == "ok") != (r["firmiana"][0] == "ok"):
                    print("  VERDICT %s elm=%s fmn=%s" % (r["name"], r["elm"], r["firmiana"]))
        for r in cmp_:
            if verdict(r) not in ("identical", "intended"):
                print("  %s %s %s" % (verdict(r), r["name"], json.dumps(r["modes"])[:300]))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", default=os.path.join(W, "bin/elm0193"))
    ap.add_argument("--firmiana", default=os.path.join(W, "bin/elmficHead"))
    ap.add_argument("--jobs", type=int, default=4, choices=range(1, 5))
    ap.add_argument("--work", default=os.path.join(os.environ.get("CLAUDE_CODE_TMPDIR", "/var/tmp"), "annjs"))
    ap.add_argument("--only")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--summary", action="store_true")
    a = ap.parse_args()
    a.work = os.path.abspath(a.work)
    results = os.path.join(a.work, "results.jsonl")
    if a.summary:
        return summary(results)
    os.makedirs(a.work, exist_ok=True)
    runner = Runner(a)
    done = set()
    if os.path.exists(results):
        done = {(r["kind"], r["name"]) for r in map(json.loads, open(results))}
    tasks = []
    for app in sorted(glob.glob(W + "/corpus/apps/*")):
        for entry in elmdiff.app_entries(app, 1000):
            name = os.path.basename(app)
            tasks.append(("app", "%s/%s" % (name, entry), runner.application, (name, app, entry)))
    for p in elmdiff.find_projects(W + "/corpus/pkgs"):
        name = os.path.relpath(p, W + "/corpus/pkgs")
        tasks.append(("pkg", name, runner.package, (name, p)))
    tasks = [t for t in tasks if (t[0], t[1]) not in done and (not a.only or a.only in t[1])]
    if a.limit:
        tasks = tasks[:a.limit]
    print("%d to do" % len(tasks), flush=True)
    lock, t0, n = threading.Lock(), time.time(), [0]
    with open(results, "a") as sink, ThreadPoolExecutor(a.jobs) as pool:
        def one(t):
            rec = t[2](*t[3])
            with lock:
                sink.write(json.dumps(rec) + "\n")
                sink.flush()
                n[0] += 1
                if n[0] % 100 == 0:
                    print("%d done, %.0f s" % (n[0], time.time() - t0), flush=True)
        list(pool.map(one, tasks))
    summary(results)


if __name__ == "__main__":
    main()
