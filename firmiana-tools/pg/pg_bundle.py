#!/usr/bin/env python3
"""pg_bundle.py OUT [--from-home DIR NAME] -- PG-MEASURE: the package set of a Browser program (pg_home.py) as one tar for the
browser, unpacked by pg_wasi.mjs (MemFS.untar) at /elm-home: home-src.tar (sources, elm.json, registry.dat: a cold cache) and
home-art.tar (the same with artifacts.dat and artifacts-firmiana.dat as elm-home-difftest has them). --from-home DIR NAME tars an
ELM_HOME that a compiler has filled (e.g. after a cold compile by the WASM compiler) as OUT/NAME.tar. Prints raw, gzip -9 and
brotli -q 11 sizes of each tar (sizes.json)."""
import gzip, io, json, os, subprocess, sys, tarfile
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pg_home


def tar(src, dst):
    with tarfile.open(dst, "w", format=tarfile.USTAR_FORMAT) as t:
        for d, dirs, files in sorted(os.walk(src)):
            dirs.sort()
            for f in sorted(files):
                p = os.path.join(d, f)
                info = t.gettarinfo(p, os.path.relpath(p, src))
                info.uid = info.gid = 0; info.uname = info.gname = ""; info.mtime = 0
                with open(p, "rb") as fh: t.addfile(info, fh)
    return dst


def sizes(path):
    raw = open(path, "rb").read()
    br = subprocess.run(["brotli", "-q", "11", "-c", path], capture_output=True).stdout
    return {"raw": len(raw), "gzip9": len(gzip.compress(raw, 9)), "brotli11": len(br)}


def main():
    out = os.path.abspath(sys.argv[1]); os.makedirs(out, exist_ok=True)
    made = {}
    if "--from-home" in sys.argv:
        i = sys.argv.index("--from-home")
        made[sys.argv[i + 2]] = tar(sys.argv[i + 1], os.path.join(out, sys.argv[i + 2] + ".tar"))
    else:
        for name, art in (("home-src", False), ("home-art", True)):
            made[name] = tar(pg_home.make(os.path.join(out, name), art), os.path.join(out, name + ".tar"))
        for app in ("app", "apperr"):                                   # the projects of bench.html
            made[app] = tar(os.path.join(HERE, app), os.path.join(out, app + ".tar"))
    report = {k: sizes(v) for k, v in made.items()}
    old = json.load(open(os.path.join(out, "sizes.json"))) if os.path.exists(os.path.join(out, "sizes.json")) else {}
    old.update(report); json.dump(old, open(os.path.join(out, "sizes.json"), "w"), indent=1)
    print(json.dumps(report, indent=1))


if __name__ == "__main__":
    main()
