#!/usr/bin/env python3
"""pg_pkgs.py --wasm FICUS.WASM --work DIR --out BUNDLE [--stack BYTES] -- PG-5b: the package bundles of the online playground.

The curated set is page/packages.json (pg_pkglist.py). FICUS.WASM builds the artifacts (pg_pkgbuild.mjs, under node) and its
stamp is in them, so it must be the compiler the page serves, linked with a deep stack: the same objects with
build_wasm.sh LINK_ONLY=1 STACK=67108864. (The page's 4 MB traps on the first build of hecrj/html-parser, mdgriffith/elm-ui,
rtfeldman/elm-css and stil4m/elm-syntax; the page itself only reads artifacts.) Writes BUNDLE, which page/build.sh takes as BUNDLE=:
  home-prebuilt.tar          the ELM_HOME the page unpacks at its start: the packages of the project it starts with (sources and
                             artifacts) and a registry.dat of the whole curated set
  app.tar                    that project (elm.json at the curated versions, src/Main.elm: the counter)
  pkg/<author>/<name>-<version>.tgz   one package each: elm.json, LICENSE, src/, artifacts-ficus.dat under 0.19.3/packages/
  pkg/index.json             {"format": 1, "base": {name: version}, "bundles": {name: {version, deps, file, bytes, sha}}}
  built.json, sizes.json     per package: ms and WASM stack of the build; raw, gzip -9 and brotli -q 11 sizes
The files are the same from one run to the next for the same sources and compiler (tar times 0, gzip without a time).
Exit 1 when a package did not build (the others' bundles are written; built.json says which)."""
import argparse, gzip, hashlib, io, json, os, shutil, subprocess, sys, tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pg_pkgsrc

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]
BASE_DIRECT = ["elm/browser", "elm/core", "elm/html"]      # the project the page starts with (app/elm.json's)


def tar_bytes(src, prefix=""):
    """a ustar tar of the files under src, names sorted, times and owners 0"""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.USTAR_FORMAT) as t:
        for d, dirs, files in os.walk(src):
            dirs.sort()
            for f in sorted(files):
                p = os.path.join(d, f)
                info = tarfile.TarInfo(prefix + os.path.relpath(p, src))
                info.size = os.path.getsize(p)
                info.mode = 0o644
                with open(p, "rb") as fh:
                    t.addfile(info, fh)
    return buf.getvalue()


def brotli(data):
    return len(subprocess.run(["brotli", "-q", "11", "-c"], input=data, capture_output=True, check=True).stdout)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wasm", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--stack", type=int, default=67108864)    # FICUS.WASM's, to report the depth used
    a = ap.parse_args()
    work, out = os.path.abspath(a.work), os.path.abspath(a.out)
    rel = pg_pkgsrc.releases()
    os.makedirs(work, exist_ok=True)
    home = pg_pkgsrc.make_home(os.path.join(work, "home-src"), rel)
    built = os.path.join(work, "built")
    shutil.rmtree(built, ignore_errors=True)
    jobs = [{"name": n, "version": rel[n]["version"], "elmjson": pg_pkgsrc.application(rel, [n])} for n in pg_pkgsrc.closure(rel, rel)]
    with open(os.path.join(work, "jobs.json"), "w") as f:
        json.dump(jobs, f)
    # node and the wasm both need a deep stack for the biggest packages' first build
    cmd = "ulimit -s 65536; exec node --stack-size=60000 \"$@\""
    log = os.path.join(work, "build.jsonl")
    with open(log, "w") as f:
        p = subprocess.run(CAP + ["timeout", "3600", "sh", "-c", cmd, "sh", os.path.join(HERE, "pg_pkgbuild.mjs"), "--wasm",
                                  os.path.abspath(a.wasm), "--home", home, "--jobs", os.path.join(work, "jobs.json"), "--out", built,
                                  "--stack", str(a.stack)], stdout=f, stderr=subprocess.PIPE, text=True, errors="replace")
    results = []
    with open(log) as f:
        for line in f:
            if line.startswith("{"):
                results.append(json.loads(line))
    if len(results) != len(jobs):
        raise SystemExit("pg_pkgs: the build stopped after %d of %d packages (exit %d): %s" % (len(results), len(jobs), p.returncode, p.stderr[-2000:]))
    failed = [r for r in results if not r["ok"]]

    # the artifacts go beside the sources
    packages = os.path.join(home, "0.19.3", "packages")
    for r in results:
        if r["ok"]:
            v = rel[r["name"]]["version"]
            shutil.copy(os.path.join(built, r["name"], v, "artifacts-ficus.dat"), os.path.join(packages, r["name"], v))

    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(os.path.join(out, "pkg"))
    base = pg_pkgsrc.closure(rel, BASE_DIRECT + ["elm/json"])
    basehome = os.path.join(work, "home-base")
    shutil.rmtree(basehome, ignore_errors=True)
    for n in base:
        shutil.copytree(os.path.join(packages, n), os.path.join(basehome, "0.19.3", "packages", n))
    shutil.copy(os.path.join(packages, "registry.dat"), os.path.join(basehome, "0.19.3", "packages"))
    open(os.path.join(basehome, "0.19.3", "packages", "lock"), "w").close()
    basetar = tar_bytes(basehome)
    with open(os.path.join(out, "home-prebuilt.tar"), "wb") as f:
        f.write(basetar)

    app = os.path.join(work, "app")
    shutil.rmtree(app, ignore_errors=True)
    shutil.copytree(os.path.join(HERE, "app", "src"), os.path.join(app, "src"))
    with open(os.path.join(app, "elm.json"), "w") as f:
        f.write(json.dumps(pg_pkgsrc.application(rel, BASE_DIRECT), indent=4) + "\n")
    with open(os.path.join(out, "app.tar"), "wb") as f:
        f.write(tar_bytes(app))

    index = {"format": 1, "base": {n: rel[n]["version"] for n in base}, "bundles": {}}
    sizes = {}
    ok = {r["name"] for r in results if r["ok"]}
    for n in sorted(rel):
        if n not in ok:
            continue
        v = rel[n]["version"]
        data = tar_bytes(os.path.join(packages, n, v), "0.19.3/packages/%s/%s/" % (n, v))
        gz = gzip.compress(data, 9, mtime=0)
        sizes[n] = {"raw": len(data), "gzip9": len(gz), "brotli11": brotli(data)}
        if n in base:
            continue
        file = "%s-%s.tgz" % (n, v)
        os.makedirs(os.path.dirname(os.path.join(out, "pkg", file)), exist_ok=True)
        with open(os.path.join(out, "pkg", file), "wb") as f:
            f.write(gz)
        index["bundles"][n] = {"version": v, "deps": rel[n]["deps"], "file": file, "bytes": len(gz), "sha": hashlib.sha256(gz).hexdigest()[:16]}
    with open(os.path.join(out, "pkg", "index.json"), "w") as f:
        json.dump(index, f, separators=(",", ":"), sort_keys=True)
    sizes["(base: home-prebuilt.tar)"] = {"raw": len(basetar), "gzip9": len(gzip.compress(basetar, 9, mtime=0)), "brotli11": brotli(basetar)}
    with open(os.path.join(out, "sizes.json"), "w") as f:
        json.dump(sizes, f, indent=1)
    with open(os.path.join(out, "built.json"), "w") as f:
        json.dump(results, f, indent=1)

    each = [s for n, s in sizes.items() if not n.startswith("(")]
    total = lambda k: sum(s[k] for s in each)
    print("pg_pkgs: %d packages built, %d failed; all %d raw %d gzip9 %d brotli11 %d; %d bundles + base %d" % (
        len(ok), len(failed), len(each), total("raw"), total("gzip9"), total("brotli11"), len(index["bundles"]), len(base)))
    print("pg_pkgs: largest " + ", ".join("%s %d/%d" % (n, s["raw"], s["gzip9"]) for n, s in
                                          sorted(((n, s) for n, s in sizes.items() if not n.startswith("(")), key=lambda x: -x[1]["gzip9"])[:5]))
    print("pg_pkgs: deepest build stack %d of %d; %.1f s in all" % (max(r["stack"] or 0 for r in results), a.stack,
                                                                    sum(r["ms"] for r in results) / 1000))
    for r in failed:
        print("FAIL %s: %s" % (r["name"], r["said"][-600:]))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
