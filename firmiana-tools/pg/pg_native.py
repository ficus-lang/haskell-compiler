#!/usr/bin/env python3
"""pg_native.py WORK NAME=COMPILER... [--runs 3] [--wasmtime WASM] [--offline] -- PG-MEASURE: the native compilers (and the WASM one under
wasmtime, real files) on the counter of firmiana-tools/pg/app: cold (a fresh project without elm-stuff and a fresh ELM_HOME of
pg_home.py without artifacts), warm (the same project and home again, main.js removed) and the type error (firmiana-tools/pg/apperr,
fresh). Each run: systemd-run --user --scope (MemoryMax=10G, no swap), timeout, /usr/bin/time (elapsed, peak RSS). Medians of
--runs; main.js of each compiler is kept as WORK/NAME/main.js, the error text as WORK/NAME/error.txt. Writes WORK/native.json."""
import json, os, shutil, statistics, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pg_home

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]


OFFLINE = []


def timed(cmd, cwd, env, log):
    p = subprocess.run(CAP + ["/usr/bin/time", "-f", "%e %M", "-o", log + ".time", "timeout", "1200"] + OFFLINE + cmd, cwd=cwd, env=env,
                       capture_output=True, text=True, errors="replace")
    e, m = open(log + ".time").read().strip().split("\n")[-1].split()
    open(log, "w").write(p.stdout + p.stderr)
    return {"exit": p.returncode, "s": float(e), "peak_mb": int(m) // 1024, "said": (p.stdout + p.stderr)}


def setup(work, app):
    proj, home = os.path.join(work, "proj"), os.path.join(work, "home")
    shutil.rmtree(proj, ignore_errors=True)
    shutil.copytree(os.path.join(HERE, app), proj)
    pg_home.make(home, False)
    return proj, home


def command(kind, compiler, wasm):
    if kind == "wasmtime":
        # the project is mapped to / (as in the browser), the home to /elm-home; a 4 MB wasm stack (wasmtime's default, 512 KB, is
        # too small for building the packages: Compiler.Type.Store.Persistent.chain nests)
        return lambda proj, home: ["wasmtime", "run", "-W", "max-memory-size=4294967296", "-W", "max-wasm-stack=4194304", "--dir", proj + "::/", "--dir", home + "::/elm-home",
                                   "--env", "ELM_HOME=/elm-home", "--env", "HOME=/", wasm, "make", "src/Main.elm", "--output=main.js"]
    return lambda proj, home: [compiler, "make", "src/Main.elm", "--output=main.js"]


def main():
    work = os.path.abspath(sys.argv[1]); os.makedirs(work, exist_ok=True)
    runs = int(sys.argv[sys.argv.index("--runs") + 1]) if "--runs" in sys.argv else 3
    # --offline: no network (unshare -rn), as in the browser: online, the compilers fetch the registry's news (Elm's Registry.latest)
    if "--offline" in sys.argv: OFFLINE[:] = ["unshare", "-rn"]
    targets = [a.split("=", 1) for a in sys.argv[2:] if "=" in a and not a.startswith("--")]
    if "--wasmtime" in sys.argv: targets.append(["wasmtime", sys.argv[sys.argv.index("--wasmtime") + 1]])
    report = {}
    for name, path in targets:
        cmd = command("wasmtime" if name == "wasmtime" else "native", path, path)
        d = os.path.join(work, name); os.makedirs(d, exist_ok=True)
        rows = {"cold": [], "warm": [], "edit": [], "edit_error": [], "error": []}
        for i in range(runs):
            proj, home = setup(os.path.join(d, "run"), "app")
            env = dict(os.environ, ELM_HOME=home); env.pop("FIRMIANA_HOME", None)
            rows["cold"].append(timed(cmd(proj, home), proj, env, os.path.join(d, "cold%d.log" % i)))
            if os.path.exists(os.path.join(proj, "main.js")): shutil.copy(os.path.join(proj, "main.js"), os.path.join(d, "main.js")); os.remove(os.path.join(proj, "main.js"))
            rows["warm"].append(timed(cmd(proj, home), proj, env, os.path.join(d, "warm%d.log" % i)))
            if os.path.exists(os.path.join(proj, "main.js")): shutil.copy(os.path.join(proj, "main.js"), os.path.join(d, "main-warm.js"))
            # the playground's loop: packages built, Main edited (a comment added: Main is compiled again), then a type error in it
            main = os.path.join(proj, "src", "Main.elm")
            open(main, "a").write("\n-- edited %d\n" % i)
            rows["edit"].append(timed(cmd(proj, home), proj, env, os.path.join(d, "edit%d.log" % i)))
            shutil.copy(os.path.join(HERE, "apperr", "src", "Main.elm"), main)
            rows["edit_error"].append(timed(cmd(proj, home), proj, env, os.path.join(d, "edit_error%d.log" % i)))
            open(os.path.join(d, "edit_error.txt"), "w").write(rows["edit_error"][-1]["said"])
            proj, home = setup(os.path.join(d, "run"), "apperr")
            env["ELM_HOME"] = home
            rows["error"].append(timed(cmd(proj, home), proj, env, os.path.join(d, "error%d.log" % i)))
            open(os.path.join(d, "error.txt"), "w").write(rows["error"][-1]["said"])
        report[name] = {k: {"median_s": statistics.median(r["s"] for r in v), "peak_mb": max(r["peak_mb"] for r in v),
                            "exits": [r["exit"] for r in v]} for k, v in rows.items()}
        print(name, json.dumps(report[name]), flush=True)
    old = json.load(open(os.path.join(work, "native.json"))) if os.path.exists(os.path.join(work, "native.json")) else {}
    old.update(report); json.dump(old, open(os.path.join(work, "native.json"), "w"), indent=1)


if __name__ == "__main__":
    main()
