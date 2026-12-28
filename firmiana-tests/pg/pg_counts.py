#!/usr/bin/env python3
"""pg_counts.py STATUS RESULTS OUT BUILD -- the summary of postrename_dist.sh.

STATUS: one "name exit-status log-file" line per suite, in the order they ran. A page test prints one JSON line per browser with
"checks": {name: "ok" | "FAIL..."}; a suite without such a line is reported by its exit status alone.
RESULTS: the folder of dist/ and summary.txt. OUT: the file to write. BUILD: pg_dist.sh's scratch (bundle/pkg/index.json)."""
import json, os, sys

PG7B_BYTES, PG7B_WASM_BR = 7231488, 2201949


def suite(name, status, log):
    total, failed, browsers, lines = 0, [], [], []
    text = open(log, encoding="utf-8", errors="replace").read() if os.path.isfile(log) else ""
    for line in text.splitlines():
        if line.startswith('{"browser"'):
            r = json.loads(line)
            browsers.append(r["browser"])
            total += len(r["checks"])
            failed += ["%s %s: %s" % (r["browser"], k, v[:200]) for k, v in r["checks"].items() if v != "ok"]
    if browsers:
        head = "%-16s %3d checks, %d failed (%s), exit %s" % (name, total, len(failed), ",".join(dict.fromkeys(browsers)), status)
    else:
        head = "%-16s exit %s" % (name, status)
        last = [l for l in text.splitlines() if l.strip()]
        if last:
            lines.append("    " + last[-1][:200])
    return [head] + ["    FAIL " + f for f in failed] + lines, total, len(failed)


def main():
    status, results, out, build = sys.argv[1:5]
    body, total, failed, bad = [], 0, 0, []
    for line in open(status, encoding="utf-8"):
        name, rc, log = line.split()
        lines, t, f = suite(name, rc, log)
        body += lines
        total += t
        failed += f
        if rc != "0":
            bad.append(name)
    head = ["page tests: %d checks, %d failed; suites that did not exit 0: %s" % (total, failed, " ".join(bad) or "none")]
    manifest = os.path.join(results, "dist", "dist-manifest.json")
    if os.path.isfile(manifest):
        m = json.load(open(manifest, encoding="utf-8"))
        head.append("dist: commit %s, %s" % (m["commit"][:9], m["compiler"]))
        head.append("dist: %d files, %d bytes (PG-7b %d, %+d)" % (len(m["files"]), m["totalBytes"], PG7B_BYTES, m["totalBytes"] - PG7B_BYTES))
        for k, v in sorted(m["files"].items()):
            if k.endswith(".wasm.br"):
                head.append("compiler .br: %s %d bytes (PG-7b %d, %+d)" % (k, v["bytes"], PG7B_WASM_BR, v["bytes"] - PG7B_WASM_BR))
    else:
        head.append("dist: not built")
    index = os.path.join(build, "bundle", "pkg", "index.json")
    if os.path.isfile(index):
        i = json.load(open(index, encoding="utf-8"))
        head.append("package bundles: %d (%d base + %d)" % (len(i["base"]) + len(i["bundles"]), len(i["base"]), len(i["bundles"])))
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(head + [""] + body) + "\n")


if __name__ == "__main__":
    main()
