#!/usr/bin/env python3
"""UTF8 (docs/notes/UTF8.md): user instructions per byte of Utf8.encode and Utf8.decode on 10 MB of ASCII, of mixed text and of Korean
text (3 bytes a character), against memcpy. By hand, not a gate step; needs perf.

usage: measure.py --elm BIN --safe SAFE --elm-home DIR
"""
import argparse, json, os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
RT = os.path.join(REPO, "..", "targets", "c")
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
REPS = 20


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    a = ap.parse_args()
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    d = tempfile.mkdtemp(prefix="utf8m-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    os.makedirs(os.path.join(d, "src"))
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f)
    with open(os.path.join(d, "src", "Probe.fmn"), "w") as f: f.write(open(os.path.join(HERE, "Probe.fmn")).read())
    subprocess.run([os.path.abspath(a.safe), os.path.abspath(a.elm), "make", "src/Probe.fmn", "--rc", "--output=prog.c"], cwd=d, env=env, check=True, capture_output=True)
    for cc in ("gcc", "clang"):
        exe = os.path.join(d, "harness_" + cc)
        subprocess.run([cc, "-std=gnu99", "-O2", "-ffp-contract=off", "-I", RT, "-DPROG=\"%s\"" % os.path.join(d, "prog.c"),
                        os.path.join(HERE, "harness.c"), "-o", exe, "-lm"], check=True)

        def count(mode, text, tunables=None):
            e = dict(os.environ)
            if tunables: e["GLIBC_TUNABLES"] = tunables
            r = subprocess.run(["perf", "stat", "-x", ",", "-e", "instructions:u", exe, mode, text, str(REPS)], capture_output=True, text=True, env=e, check=True)
            n = int(r.stdout.split()[0])
            ins = [int(l.split(",")[0]) for l in r.stderr.splitlines() if "instructions" in l]
            return sum(ins), n

        print("%s -O2, instructions per byte (%d times, less the run that does nothing)" % (cc, REPS))
        for text in ("ascii", "mixed", "korean"):
            base, n = count("none", text)
            row = []
            for name, mode, tun in (("memcpy", "memcpy", None), ("memcpy without rep movsb", "memcpy", "glibc.cpu.x86_rep_movsb_threshold=1000000000"),
                                    ("validation alone", "scan", None), ("decode", "decode", None), ("encode", "encode", None)):
                ins, _ = count(mode, text, tun)
                row.append("%s %.4f" % (name, (ins - base) / float(REPS * n)))
            print("  %-6s %d bytes: %s" % (text, n, ", ".join(row)))


if __name__ == "__main__":
    main()
