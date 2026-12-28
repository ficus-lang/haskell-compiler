#!/usr/bin/env python3
"""measure.py build|run|table --c DIR --out DIR [--only a,b] [--rules none,a,b,c] [--cc gcc] [--runs 3] [--cpu 5] (BENCH-PERF4)

DIR of --c holds NAME.c of `fmn make --optimize --output=NAME.c` (morphic programs as m-NAME.c). `build` writes OUT/NAME.RULE
(inline.py's rules) and OUT/build.json (compiler's user time, peak memory, text size); `run` runs the variants in turn, pinned,
FMN_WORKERS=0, and adds instructions:u and cycles:u to OUT/run.json, the outputs compared by hash; `table` prints the medians
relative to `none`. Run it inside one memory-capped scope (systemd-run ... MemoryMax=10G).
"""
import argparse, concurrent.futures, hashlib, importlib.util, json, math, os, resource, statistics, subprocess, sys
import inline

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
REF = os.path.join(WORK, "bench", "ref")
FLAGS = ["-std=c99", "-O2", "-ffp-contract=off", "-fno-math-errno", "-mpopcnt", "-w"]
LIBS = ["-pthread", "-lm"]
SHIMS = {"pidigits-gmp": ["-I" + os.path.join(HERE, "..", "..", "runtime"), os.path.join(HERE, "..", "clbg", "pidigits-gmp", "c", "shim.c"), "-lgmp"]}     # C of the project itself

# NAME: (arguments, stdin); stdin "fasta:N" is the fasta output of size N, "m:NAME:REPS" the input of a morphic case
SIZES = {
    "binary-trees": (["17"], None), "fannkuch-redux": (["10"], None), "fasta": (["2500000"], None),
    "k-nucleotide": ([], "fasta:1000000"), "mandelbrot": (["3000"], None), "mandelbrot-1px": (["2000"], None),
    "n-body": (["4000000"], None), "pidigits": (["3000"], None), "pidigits-gmp": (["8000"], None),
    "regex-redux": ([], "fasta:300000"), "reverse-complement": ([], "fasta:5000000"), "spectral-norm": (["2000"], None),
    "pagesieve": (["2000000000", "524288", "1"], None), "countplan": (["100000000000000"], None),
    "m-calc": ([], "m:calc:60"), "m-calc-adapted": ([], "m:calc-adapted:200"), "m-cfold": ([], "m:cfold:60"),
    "m-deriv": ([], "m:deriv:60"), "m-lisp": ([], "m:lisp:3"), "m-nql": ([], "m:nql:1"),
    "m-nqueens_functional": ([], "m:nqueens_functional:1"), "m-nqueens_iterative": ([], "m:nqueens_iterative:1"),
    "m-parse_json": ([], "m:parse_json:5"), "m-parse_json-adapted": ([], "m:parse_json-adapted:10"),
    "m-primes_sieve": ([], "m:primes_sieve:5000"), "m-rbtree": ([], "m:rbtree:4"), "m-rbtree_ck": ([], "m:rbtree_ck:2"),
    "m-text_stats": ([], "m:text_stats:60"), "m-unify": ([], "m:unify:4"), "m-words_trie": ([], "m:words_trie:200"),
}


def morphic_input(spec):
    """the stdin that bench/morphic/build.py writes, with other repetitions"""
    name, reps = spec.rsplit(":", 1)
    s = importlib.util.spec_from_file_location("morphic_build", os.path.join(HERE, "..", "morphic", "build.py"))
    b = importlib.util.module_from_spec(s)
    s.loader.exec_module(b)
    extra, base = b.CASES[name][1], b.VARIANT_OF.get(name, name)
    if extra is not None:
        return b"%d\n" % int(reps) + extra.encode()
    data = b"%d\n" % int(reps)
    for part in b.INPUT_FILES[base]:
        with open(os.path.join(REF, "morphic", "src", "samples", "sample-input", part), "rb") as f:
            data += f.read() + (b"" if base in b.AS_IS else b"\n")
    return data


def stdin_file(spec, out):
    if spec is None:
        return os.devnull
    path = os.path.join(out, "in-" + spec.replace(":", "-"))
    if not os.path.exists(path):
        kind, rest = spec.split(":", 1)
        with open(path + ".new", "wb") as f:
            if kind == "fasta":
                subprocess.run([os.path.join(REF, "clbg", "build", "fasta"), rest], stdout=f, check=True)
            else:
                f.write(morphic_input(rest))
        os.rename(path + ".new", path)
    return path


def compile_one(src, exe, cc, extra=[]):
    """(user seconds, peak MB, text bytes) of one compile"""
    pid = os.posix_spawnp(cc, [cc] + FLAGS + [src] + extra + ["-o", exe] + LIBS, os.environ)
    _, status, ru = os.wait4(pid, 0)
    if status:
        sys.exit("%s: %s failed" % (src, cc))
    text = int(subprocess.run(["size", exe], capture_output=True, text=True, check=True).stdout.split("\n")[1].split()[0])
    return ru.ru_utime + ru.ru_stime, ru.ru_maxrss / 1024, text


def perf(cmd, stdin, cpu, limit=300):
    """(instructions:u, cycles:u, sha256 of stdout, stderr) of one pinned run"""
    env = dict(os.environ, FMN_WORKERS="0", RAYON_NUM_THREADS="1", OMP_NUM_THREADS="1")
    with open(stdin, "rb") as i:
        p = subprocess.run(["perf", "stat", "-x,", "-e", "instructions:u,cycles:u", "--log-fd", "2", "taskset", "-c", str(cpu)] + cmd,
                           stdin=i, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, timeout=limit)
    err = p.stderr.decode(errors="replace").split("\n")
    n = {k: int(l.split(",")[0]) for l in err for k in ("instructions", "cycles") if l.count(",") > 3 and k in l.split(",")[2]}
    if p.returncode or len(n) != 2:
        sys.exit("%s: exit %d\n%s" % (cmd, p.returncode, "\n".join(err)[-800:]))
    return n["instructions"], n["cycles"], hashlib.sha256(p.stdout).hexdigest(), "\n".join(err)


def load(path):
    if os.path.exists(path):
        with open(path) as f:
            return json.load(f)
    return {}


def save(path, value):
    with open(path + ".new", "w") as f:
        json.dump(value, f, indent=1)
    os.rename(path + ".new", path)


def main():
    ap = argparse.ArgumentParser(usage=__doc__)
    ap.add_argument("what", choices=["build", "run", "table"])
    ap.add_argument("--c", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--only")
    ap.add_argument("--rules", default="none,a,b,c")
    ap.add_argument("--cc", default="gcc")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--cpu", type=int, default=5)
    a = ap.parse_args()
    names = a.only.split(",") if a.only else sorted(n for n in SIZES if os.path.exists(os.path.join(a.c, n + ".c")))
    rules = a.rules.split(",")
    os.makedirs(a.out, exist_ok=True)
    builds, runs = load(os.path.join(a.out, "build.json")), load(os.path.join(a.out, "run.json"))

    def make(job):
        name, rule = job
        with open(os.path.join(a.c, name + ".c")) as f:
            text, marked, total = inline.mark(f.read(), rule)
        src = os.path.join(a.out, "%s.%s.c" % (name, rule))
        with open(src, "w") as f:
            f.write(text)
        secs, peak, size = compile_one(src, os.path.join(a.out, "%s.%s" % (name, rule)), a.cc, SHIMS.get(name, []))
        os.remove(src)
        return name, rule, {"cc_s": round(secs, 3), "cc_mb": round(peak), "text": size, "marked": marked, "functions": total}

    if a.what == "build":
        with concurrent.futures.ThreadPoolExecutor(2) as ex:
            for name, rule, r in ex.map(make, [(n, r) for n in names for r in rules if r not in builds.get(n, {})]):
                builds.setdefault(name, {})[rule] = r
                save(os.path.join(a.out, "build.json"), builds)
    elif a.what == "run":
        for name in names:
            args, stdin = SIZES[name]
            path = stdin_file(stdin, a.out)
            for _ in range(a.runs):
                for rule in rules:
                    i, c, digest, _ = perf([os.path.join(a.out, "%s.%s" % (name, rule))] + args, path, a.cpu)
                    runs.setdefault(name, {}).setdefault(rule, []).append([i, c, digest])
            digests = {r[2] for v in runs[name].values() for r in v}
            if len(digests) != 1:
                print("%s: OUTPUTS DIFFER" % name)
            save(os.path.join(a.out, "run.json"), runs)
    else:
        logs = {}
        print("| program | G instr, G cycles | " + " | ".join("%s: instr, cycles, text, cc time" % r for r in rules if r != "none") + " |")
        for name in names:
            if name not in runs:
                continue
            med = {r: [statistics.median(x[k] for x in v) for k in (0, 1)] for r, v in runs[name].items()}
            row = "| %s | %.2f, %.3f |" % (name, med["none"][0] / 1e9, med["none"][1] / 1e9)
            for r in rules:
                if r == "none" or r not in med:
                    continue
                b, b0 = builds[name][r], builds[name]["none"]
                v = [med[r][0] / med["none"][0], med[r][1] / med["none"][1], b["text"] / b0["text"], b["cc_s"] / b0["cc_s"]]
                for k in range(4):
                    logs.setdefault((r, k), []).append(math.log(v[k]))
                row += " %.3f, %.3f, %.3f, %.2f |" % tuple(v)
            print(row + ("" if len({x[2] for v in runs[name].values() for x in v}) == 1 else " OUTPUTS DIFFER"))
        print("| geometric mean | |" + "|".join(" " + ", ".join("%.3f" % math.exp(statistics.mean(logs[r, k])) for k in range(4)) + " "
                                                for r in rules if (r, 0) in logs) + "|")


if __name__ == "__main__":
    main()
