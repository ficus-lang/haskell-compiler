#!/usr/bin/env python3
"""ann.py -- ANN-bench: the reproducible benchmark behind docs/BENCH-ANN.md. Standard library only.

Two parts, each program built from the same .elm file for every leg:
  suite   the programs of targets/suite.json. The 16 suite entries use 13 distinct Elm programs (the rest differ only in
          their hand written C), so there are 13 rows. Legs: Elm 0.19.3 JS without and with --optimize (the baseline),
          Firmiana JS --optimize, Firmiana WASM (node:wasi), Firmiana native (--rc, gcc -O2).
  curry   curry/src/*.elm: five call shapes, 100 million iterations each: Elm JS and Firmiana JS (--optimize), Firmiana native.

The programs print with Debug.log, which --optimize refuses. For the --optimize builds only, a temporary copy of the
source calls a local `annLog` instead, and the emitted JavaScript of that one function is patched to print what
Debug.log prints. Nothing else changes, and the output check covers it.

Every timed run is a whole process: wall time and max RSS from wait4 in a small C parent, `nice`, `taskset -c CPUS`,
one untimed warm up, then --runs timed rounds with the legs interleaved. Every run's stdout must equal the reference
(targets/golden for suite, Elm's own output for curry) and exit with status 0, else the script fails.
The whole script runs inside a 4 GB systemd scope when systemd-run is available.
Load: before each program the script waits for a 1 minute load below --max-load, and it measures a program again when the
load afterwards is more than 0.5 above that (the benchmark's own load stays under it). It gives up waiting, and keeps
what it measures, after --wait-minutes in total. The load around every program is in the --json file.

  ann.py [--runs 7] [--cpus 2,3] [--max-load 2] [--wait-minutes 60] [--only a,b] [--parts suite,curry] [--json FILE] [--md FILE]
  env: WASI_SDK_PATH (default /opt/wasi-sdk), CLAUDE_CODE_TMPDIR or TMPDIR (where the builds go)
"""
import argparse, datetime, hashlib, json, math, os, platform, re, shutil, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))          # the compiler worktree
sys.path.insert(0, os.path.dirname(HERE))
import mainbranch                                      # noqa: E402
WORK_ROOT = os.path.dirname(REPO)                      # the workspace: bin/, elm-home-difftest/
TARGETS = os.path.join(REPO, "targets")
RUN_WASI = os.path.join(REPO, "firmiana-tools", "wasm", "run_wasi.mjs")

NATIVE_FLAGS = ["-std=c99", "-O2", "-ffp-contract=off"]
CURRY = ["CurryBase", "CurryKnown", "CurryPartial", "CurryOver", "CurryClosure"]
CURRY_N = 100_000_000
SUITE_LEGS = [("elmdev", "Elm JS, no --optimize"), ("elm", "Elm JS"), ("fmnjs", "Firmiana JS"), ("wasm", "Firmiana WASM"),
              ("native", "Firmiana native")]
CURRY_LEGS = [("elm", "Elm JS"), ("fmnjs", "Firmiana JS"), ("native", "Firmiana native")]
RATIO_LEGS = ["fmnjs", "wasm", "native"]           # each against "elm" (--optimize)
# table label of a program whose suite name only makes sense beside the other entries with the same source
LABEL = {"sieve_user": "sieve"}
# a program whose native run is under this mostly measures how fast the runtime starts
SHORT_NATIVE_MS = 20

TIMER_C = r"""
#define _GNU_SOURCE
#include <stdio.h>
#include <time.h>
#include <unistd.h>
#include <sys/resource.h>
#include <sys/wait.h>
/* timer OUT CMD ARGS... : run CMD, write "wall_ms max_rss_kib" to OUT, exit with CMD's status */
int main(int argc, char **argv) {
    struct timespec a, b; struct rusage ru; int st; pid_t p; FILE *f;
    if (argc < 3) return 2;
    clock_gettime(CLOCK_MONOTONIC, &a);
    p = fork();
    if (p == 0) { execvp(argv[2], argv + 2); _exit(127); }
    if (p < 0 || wait4(p, &st, 0, &ru) < 0) return 2;
    clock_gettime(CLOCK_MONOTONIC, &b);
    f = fopen(argv[1], "w");
    if (!f) return 2;
    fprintf(f, "%.3f %ld\n", (b.tv_sec - a.tv_sec) * 1e3 + (b.tv_nsec - a.tv_nsec) / 1e6, ru.ru_maxrss);
    fclose(f);
    return WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
}
"""


class Failed(Exception):
    pass


def sh(cmd, cwd=None, env=None, timeout=900):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    if p.returncode != 0:
        raise Failed("%s\n  exit %d\n%s" % (" ".join(cmd), p.returncode, (p.stderr or p.stdout)[-1500:]))
    return p.stdout


def first_line(cmd):
    try:
        return sh(cmd).strip().split("\n")[0]
    except (Failed, OSError):
        return None


def loadavg():
    return os.getloadavg()[0]


def read(path, default=""):
    try:
        return open(path).read().strip()
    except OSError:
        return default


def same_file(a, b):
    return open(a, "rb").read() == open(b, "rb").read()


class Bench:
    def __init__(self, a):
        self.a = a
        self.work = tempfile.mkdtemp(prefix="annbench.", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
        home = os.path.join(self.work, "elm-home")      # a private package cache for both compilers
        os.makedirs(home)
        sh(["cp", "-r", "--reflink=auto", os.path.join(WORK_ROOT, "elm-home-difftest", "0.19.3"), home])
        self.env = dict(os.environ, ELM_HOME=home, WASI_SDK_PATH=os.environ.get("WASI_SDK_PATH") or "/opt/wasi-sdk")
        self.env.pop("FIRMIANA_HOME", None)
        self.timer = os.path.join(self.work, "timer")
        src = self.timer + ".c"
        open(src, "w").write(TIMER_C)
        sh(["gcc", "-O2", src, "-o", self.timer])
        self.max_load_seen = 0.0
        self.deadline = time.time() + 60 * a.wait_minutes
        self.repeated = 0

    def wait_quiet(self, name):
        said = False
        while loadavg() >= self.a.max_load and time.time() < self.deadline:
            if not said:
                print("%s: waiting for load below %.1f (now %.2f)" % (name, self.a.max_load, loadavg()), file=sys.stderr, flush=True)
                said = True
            time.sleep(10)

    # ---- builds --------------------------------------------------------------------------
    def project(self, src_dir, name):
        """a fresh copy of the Elm project at src_dir (sources and elm.json only), set to elm-version 0.19.3"""
        d = os.path.join(self.work, name)
        os.makedirs(d)
        shutil.copytree(os.path.join(src_dir, "src"), os.path.join(d, "src"))
        j = open(os.path.join(src_dir, "elm.json")).read()
        j = re.sub(r'("elm-version"\s*:\s*")[^"]*(")', r"\g<1>0.19.3\g<2>", j)
        open(os.path.join(d, "elm.json"), "w").write(j)
        return d

    def make(self, compiler, proj, module, out, *flags):
        # each compiler gets its own elm-stuff: the two caches must not mix
        shutil.rmtree(os.path.join(proj, "elm-stuff"), ignore_errors=True)
        sh([compiler, "make", "src/%s.elm" % module, "--output=" + out] + list(flags), cwd=proj, env=self.env)
        if not os.path.exists(os.path.join(proj, out)):
            raise Failed("%s wrote no %s for %s" % (compiler, out, module))
        return os.path.join(proj, out)

    def js_cmd(self, js, module):
        runner = js[:-3] + ".run.js"
        open(runner, "w").write("require(%s).Elm.%s.init();\n" % (json.dumps(js), module))
        return ["node", runner]

    def optimized_copy(self, proj, module):
        """a copy of the project whose Debug.log calls go to a local annLog, so that --optimize accepts it"""
        d = proj + "-opt"
        shutil.copytree(proj, d, ignore=shutil.ignore_patterns("elm-stuff"))
        path = os.path.join(d, "src", module + ".elm")
        text = open(path, encoding="utf-8").read()
        if "Debug.log" not in text:
            raise Failed(path + ": no Debug.log to replace")
        text = text.replace("Debug.log", "annLog") + "\n\nannLog : String -> () -> ()\nannLog s unit =\n    unit\n"
        open(path, "w", encoding="utf-8").write(text)
        return d

    def make_optimized_js(self, compiler, proj, module, out):
        js = self.make(compiler, proj, module, out, "--optimize")
        text = open(js, encoding="utf-8").read()
        pat = r"(var \$author\$project\$%s\$annLog = F2\(\s*function \(s, unit\) \{\s*)return unit;" % module
        text, n = re.subn(pat, lambda m: m.group(1) + "console.log(s + ': ()');\n\t\treturn unit;", text)
        if n != 1:
            raise Failed("%s: could not patch annLog (%d matches)" % (js, n))
        open(js, "w", encoding="utf-8").write(text)
        return js

    def build(self, proj, module, legs):
        cmds, info = {}, {}
        keys = [k for k, _ in legs]
        opt = self.optimized_copy(proj, module)
        if "elmdev" in keys:
            cmds["elmdev"] = self.js_cmd(self.make(self.a.elm, proj, module, "elmdev.js"), module)
        elm_js = self.make_optimized_js(self.a.elm, opt, module, "elm.js")
        cmds["elm"] = self.js_cmd(elm_js, module)
        fmn_js = self.make_optimized_js(self.a.firmiana, opt, module, "fmn.js")
        cmds["fmnjs"] = self.js_cmd(fmn_js, module)
        info["js_identical"] = same_file(elm_js, fmn_js)
        if "wasm" in keys:
            wasm = self.make(self.a.firmiana, proj, module, "fmn.wasm", "--target=wasm")
            cmds["wasm"] = ["node", "--no-warnings", RUN_WASI, wasm]
        c = self.make(self.a.firmiana, proj, module, "fmn.c", "--rc")
        exe = os.path.join(proj, "fmn.bin")
        sh(["gcc"] + NATIVE_FLAGS + [c, "-o", exe, "-lm", "-lpthread"])
        cmds["native"] = [exe]
        return cmds, info

    # ---- runs ----------------------------------------------------------------------------
    def run_once(self, cmd, ref, what):
        meas = os.path.join(self.work, "meas")
        full = ["nice", "taskset", "-c", self.a.cpus, self.timer, meas] + cmd
        p = subprocess.run(full, capture_output=True, timeout=900, env=self.env)
        if p.returncode != 0:
            raise Failed("%s: exit %d\n%s" % (what, p.returncode, p.stderr.decode("utf-8", "replace")[-800:]))
        # every leg prints Debug.log's "text: ()"; the golden files hold "text"
        lines = [l[:-4] if l.endswith(": ()") else l for l in p.stdout.decode("utf-8").split("\n")][:-1]
        if ref is not None and lines != ref:
            d = next(((x, y) for x, y in zip(ref + [None], lines + [None]) if x != y), None)
            raise Failed("%s: output differs from the reference: %r" % (what, d))
        ms, rss = open(meas).read().split()
        return float(ms), int(rss), lines

    def measure(self, name, cmds, ref):
        while True:
            self.wait_quiet(name)
            res = self.measure_once(name, cmds, ref)
            if max(res["load"]) <= self.a.max_load + 0.5 or time.time() >= self.deadline:
                self.max_load_seen = max([self.max_load_seen] + res["load"])
                return res
            self.repeated += 1
            print("%s: load went to %.2f, measuring again" % (name, max(res["load"])), file=sys.stderr, flush=True)

    def measure_once(self, name, cmds, ref):
        for leg, cmd in cmds.items():
            self.run_once(cmd, ref, "%s %s (warm up)" % (name, leg))
        before = loadavg()
        runs = {leg: [] for leg in cmds}
        for _ in range(self.a.runs):
            for leg, cmd in cmds.items():
                ms, rss, _ = self.run_once(cmd, ref, "%s %s" % (name, leg))
                runs[leg].append((ms, rss))
        after = loadavg()
        res = {"load": [round(before, 2), round(after, 2)], "legs": {}}
        for leg, rs in runs.items():
            ts = [r[0] for r in rs]
            res["legs"][leg] = {"ms": statistics.median(ts), "ms_min": min(ts), "ms_max": max(ts),
                                "rss_kib": statistics.median(r[1] for r in rs), "all_ms": ts}
        print("%-14s %s  load %.2f" % (name, "  ".join("%s %.1f ms %.0f MB" % (k, v["ms"], v["rss_kib"] / 1024)
                                                      for k, v in res["legs"].items()), after), file=sys.stderr, flush=True)
        return res

    # ---- the two parts -------------------------------------------------------------------
    def golden(self, name):
        return open(os.path.join(TARGETS, "golden", name + ".txt"), encoding="utf-8").read().split("\n")[:-1]

    def suite(self, only):
        cfg = json.load(open(os.path.join(TARGETS, "suite.json")))
        groups = {}
        for t in cfg["tests"]:
            groups.setdefault((t["elm"]["dir"], t["elm"]["main"]), []).append(t["name"])
        out = {}
        for (d, main), names in groups.items():
            name = names[0]
            if only and not only.intersection(names):
                continue
            module = os.path.splitext(os.path.basename(main))[0]
            ref = self.golden(name)
            for other in names[1:]:
                if self.golden(other) != ref:
                    raise Failed("golden files of %s and %s differ" % (name, other))
            proj = self.project(os.path.join(TARGETS, "elm", d), "suite-" + d)
            cmds, info = self.build(proj, module, SUITE_LEGS)
            out[name] = dict(self.measure(name, cmds, ref), aliases=names[1:], **info)
        return out

    def curry(self, only):
        out = {}
        proj = self.project(os.path.join(HERE, "curry"), "curry")
        answer = None
        for module in CURRY:
            if only and module not in only:
                continue
            sub = os.path.join(proj, module)
            os.makedirs(sub)
            shutil.copytree(os.path.join(proj, "src"), os.path.join(sub, "src"))
            shutil.copy(os.path.join(proj, "elm.json"), sub)
            cmds, info = self.build(sub, module, CURRY_LEGS)
            ref = self.run_once(cmds["elm"], None, module)[2]      # Elm is the reference
            if answer is not None and ref != answer:
                raise Failed("%s: the five programs must print the same number: %r, %r" % (module, ref, answer))
            answer = ref
            out[module] = dict(self.measure(module, cmds, ref), **info)
        return out

    # ---- environment ---------------------------------------------------------------------
    def environment(self):
        cpu = next((l.split(":", 1)[1].strip() for l in open("/proc/cpuinfo") if l.startswith("model name")), "?")
        mem = int(next(l for l in open("/proc/meminfo") if l.startswith("MemTotal")).split()[1]) / 1024 / 1024
        sdk = self.env["WASI_SDK_PATH"]
        firmiana = os.path.realpath(self.a.firmiana)
        return {
            "date": datetime.datetime.now().isoformat(timespec="seconds"),
            "cpu": cpu, "logical_cpus": os.cpu_count(), "ram_gib": round(mem, 1),
            "kernel": platform.release(),
            "os": next((l.split("=", 1)[1].strip().strip('"') for l in read("/etc/os-release").split("\n")
                        if l.startswith("PRETTY_NAME=")), "?"),
            "governor": read("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", "?"),
            "pinned_cpus": self.a.cpus, "runs": self.a.runs,
            "elm": first_line([self.a.elm, "--version"]),
            "firmiana_binary": os.path.basename(self.a.firmiana),
            "firmiana_sha256": hashlib.sha256(open(firmiana, "rb").read()).hexdigest()[:16],
            "firmiana_commit": first_line(["git", "-C", REPO, "merge-base", "HEAD", mainbranch.branch(REPO)]),
            "node": first_line(["node", "--version"]),
            "gcc": first_line(["gcc", "--version"]),
            "wasm_clang": first_line([os.path.join(sdk, "bin", "clang"), "--version"]),
        }


# ---- report --------------------------------------------------------------------------------
def fmt_ms(ms):
    return "%.1f" % ms if ms < 100 else "%.0f" % ms


def fmt_ratio(r):
    return "%.2f" % r


def geomean(xs):
    return math.exp(sum(math.log(x) for x in xs) / len(xs))


def md_table(head, rows):
    out = ["| " + " | ".join(head) + " |", "|" + "|".join(["---"] + ["--:"] * (len(head) - 1)) + "|"]
    return "\n".join(out + ["| " + " | ".join(r) + " |" for r in rows])


def report(res):
    out = []
    s = res.get("suite") or {}
    if s:
        short = [n for n, r in s.items() if r["legs"]["native"]["ms"] < SHORT_NATIVE_MS]
        compute = [n for n in s if n not in short]
        titles = dict(SUITE_LEGS)
        head = ["program"] + [t for _, t in SUITE_LEGS] + [titles[k] + " / Elm" for k in RATIO_LEGS]
        for title, names in (("Compute programs", compute), ("Short programs (mostly runtime startup)", short)):
            if not names:
                continue
            for what, key, cell in (("wall time (ms)", "ms", fmt_ms), ("max RSS (MB)", "rss_kib", lambda v: "%.1f" % (v / 1024))):
                rows = []
                for n in names:
                    l = s[n]["legs"]
                    rows.append([LABEL.get(n, n)] + [cell(l[k][key]) for k, _ in SUITE_LEGS]
                                + [fmt_ratio(l[k][key] / l["elm"][key]) for k in RATIO_LEGS])
                means = [fmt_ratio(geomean([s[n]["legs"][k][key] / s[n]["legs"]["elm"][key] for n in names]))
                         for k in RATIO_LEGS]
                rows.append(["**geometric mean**"] + [""] * len(SUITE_LEGS) + ["**%s**" % x for x in means])
                out += ["### %s: %s" % (title, what), md_table(head, rows)]
        out += ["Firmiana JS byte-identical to Elm JS: %d of %d; differs: %s." % (
            sum(1 for r in s.values() if r.get("js_identical")), len(s),
            ", ".join(n for n, r in s.items() if not r.get("js_identical")) or "none")]
    c = res.get("curry") or {}
    if c:
        base = c.get("CurryBase", {}).get("legs")
        rows = []
        for n, r in c.items():
            l = r["legs"]
            row = [n] + [fmt_ms(l[k]["ms"]) for k, _ in CURRY_LEGS]
            if base:
                for k in ("elm", "native"):
                    extra = (l[k]["ms"] - base[k]["ms"]) * 1e6 / CURRY_N
                    row.append("-" if n == "CurryBase" else "%.1f" % (extra if abs(extra) >= 0.05 else 0.0))
            row.append(fmt_ratio(l["native"]["ms"] / l["elm"]["ms"]))
            rows.append(row)
        head = ["program"] + [t for _, t in CURRY_LEGS]
        if base:
            head += ["Elm JS: extra ns per iteration", "native: extra ns per iteration"]
        out += ["### Currying: wall time (ms), 100 million iterations", md_table(head + ["native / Elm"], rows)]
    return "\n\n".join(out) + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", default=os.path.join(WORK_ROOT, "bin", "elm0193"))
    ap.add_argument("--firmiana", default=os.path.join(WORK_ROOT, "bin", "elmficHead"))
    ap.add_argument("--runs", type=int, default=7)
    ap.add_argument("--cpus", default="2,3")
    ap.add_argument("--max-load", type=float, default=2.0, help="measure a program only when the 1 minute load is below this")
    ap.add_argument("--wait-minutes", type=float, default=60, help="the most time to spend waiting for that")
    ap.add_argument("--parts", default="suite,curry")
    ap.add_argument("--only", help="comma separated program names")
    ap.add_argument("--json", help="write all measurements here")
    ap.add_argument("--md", help="write the markdown tables here (default: stdout)")
    ap.add_argument("--from-json", help="only print the tables of an earlier --json file")
    a = ap.parse_args()
    if a.from_json:
        sys.stdout.write(report(json.load(open(a.from_json))))
        return 0
    if not os.environ.get("ANN_CAPPED") and shutil.which("systemd-run"):
        os.environ["ANN_CAPPED"] = "1"
        os.execvp("systemd-run", ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0",
                                  sys.executable, os.path.abspath(__file__)] + sys.argv[1:])
    a.elm, a.firmiana = os.path.abspath(a.elm), os.path.abspath(a.firmiana)
    b = Bench(a)
    b.wait_quiet("start")
    start_load = loadavg()
    only = set(a.only.split(",")) if a.only else None
    try:
        res = {"environment": b.environment()}
        for part in a.parts.split(","):
            res[part] = getattr(b, part)(only)
        res["environment"]["load_start"] = round(start_load, 2)
        res["environment"]["load_end"] = round(loadavg(), 2)
        res["environment"]["load_max"] = round(max(b.max_load_seen, start_load), 2)
        res["environment"]["programs_measured_again"] = b.repeated
    except Failed as e:
        print("ann: FAILED\n%s" % e, file=sys.stderr)
        return 1
    finally:
        shutil.rmtree(b.work, ignore_errors=True)
    if a.json:
        os.makedirs(os.path.dirname(os.path.abspath(a.json)), exist_ok=True)
        json.dump(res, open(a.json, "w"), indent=1)
    print(json.dumps(res["environment"], indent=1), file=sys.stderr)
    if a.md:
        open(a.md, "w").write(report(res))
    else:
        sys.stdout.write(report(res))
    return 0


if __name__ == "__main__":
    sys.exit(main())
