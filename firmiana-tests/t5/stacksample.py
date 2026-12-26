#!/usr/bin/env python3
"""stacksample.py --c FIRMIANA_E1_C --out SAMPLES [--runs 3] -- CMD ARG...   (run in the project directory)
   stacksample.py --report SAMPLES [--focus NAME...]
PERF-t5a: stack samples of a translated compiler, where perf may not record call chains. CMD is run RUNS times with
firmiana-tools/t5/perf/sample.c preloaded: a sample every 4 ms of CPU time. C functions are named after the
`/* cNNN module.name */` comments of FIRMIANA_E1_C. A frame outside the program (libc) is `_outside`.

The report: inclusive shares; of the samples whose innermost translated frame is in Dict, Set or List (with the runtime below
it), the first caller outside them; the same for free. --focus: only the callers of the functions whose name holds NAME."""
import argparse, array, bisect, collections, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(os.path.dirname(os.path.dirname(HERE)), "firmiana-tools", "t5")

LIBRARY = re.compile(r"^(elm/core:(Dict|Set|List|Basics|Maybe|Tuple|String|Char|Result)\b|author/project:T5\.|fmn_|_)")


def names_of(path):
    names = {}
    rx = re.compile(r"^/\* c(\d+) (\S+)")
    with open(path, errors="replace") as f:
        for line in f:
            if line.startswith("/* c"):
                m = rx.match(line)
                if m: names.setdefault(m.group(1), m.group(2))
    return names


def symbols_of(exe):
    """(sorted start addresses, names) of the functions of exe"""
    starts, syms = [], []
    for line in subprocess.run(["nm", "-n", "--defined-only", exe], capture_output=True, text=True).stdout.splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[1] in "tTwW":
            starts.append(int(parts[0], 16)); syms.append(parts[2])
    return starts, syms


def sample(a):
    names = names_of(a.c)
    work = os.path.abspath(a.out) + ".work"
    os.makedirs(work, exist_ok=True)
    lib, raw = os.path.join(work, "sample.so"), os.path.join(work, "raw")
    subprocess.run(["gcc", "-O2", "-shared", "-fPIC", "-o", lib, os.path.join(TOOL, "perf", "sample.c"), "-ldl"], check=True)
    starts, syms = symbols_of(os.path.realpath(a.cmd[0]))
    samples = []
    for _ in range(a.runs):
        if os.path.exists(raw): os.remove(raw)
        p = subprocess.run(a.cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=dict(os.environ, LD_PRELOAD=lib, SAMPLE_OUT=raw))
        if p.returncode: sys.exit("the command failed: exit %d" % p.returncode)
        data = array.array("Q", open(raw, "rb").read())
        load, i = data[1], 2
        while i < len(data):
            n = data[i]
            stack = []
            for k, address in enumerate(data[i + 1:i + 1 + n]):
                # a return address points behind the call
                j = bisect.bisect_right(starts, address - load - (1 if k else 0)) - 1
                if j < 0 or address < load or address - load > starts[-1] + 0x10000:
                    stack.append("_outside")  # libc and the other libraries
                    continue
                s = syms[j]
                m = re.match(r"(?:f|entry)(\d+)_", s)
                stack.append(names.get(m.group(1), s) if m else s)
            samples.append(stack)
            i += 1 + n
    json.dump(samples, open(a.out, "w"))
    print("%d samples" % len(samples))


def short(n):
    return re.sub(r"^author/project:(Compiler\.)?", "", n).replace("elm/core:", "")


def report(a):
    samples = json.load(open(a.report))
    total = len(samples) or 1
    print("%d samples" % len(samples))

    def table(title, counter, n=a.top):
        print("\n" + title)
        for name, c in counter.most_common(n): print("%6.1f%%  %s" % (100.0 * c / total, short(name)))

    if a.focus:
        for f in a.focus:
            inc = 0; callers = collections.Counter()
            for s in samples:
                hits = [i for i, n in enumerate(s) if f in n]
                if not hits: continue
                inc += 1
                i = hits[-1]
                chain = []
                for n in s[i + 1:]:
                    if not LIBRARY.match(n) and f not in n and (not chain or chain[-1] != short(n)): chain.append(short(n))
                    if len(chain) == 3: break
                callers[" <- ".join(chain)] += 1
            table("%s: %.1f%% inclusive; callers" % (f, 100.0 * inc / total), callers)
        return
    inc = collections.Counter()
    for s in samples:
        for n in set(s):
            if not n.startswith(("_", "main")): inc[n] += 1
    table("inclusive", inc, 3 * a.top)
    for title, test in (("Dict and Set", lambda n: n.startswith(("elm/core:Dict", "elm/core:Set", "author/project:T5.Map", "author/project:T5.Set"))),
                        ("List", lambda n: n.startswith(("elm/core:List", "author/project:T5.List"))),
                        ("free", lambda n: n.startswith("fmn_free"))):
        callers = collections.Counter(); n_in = 0
        for s in samples:
            # the innermost frame that is not a part of the runtime, or free itself
            top = next((n for n in s if (test(n) if title == "free" else not n.startswith(("fmn_", "_")))), None)
            if top is None or not test(top): continue
            n_in += 1
            chain = []
            for n in s[s.index(top) + 1:]:
                if not LIBRARY.match(n) and (not chain or chain[-1] != short(n)): chain.append(short(n))
                if len(chain) == 2: break
            callers[" <- ".join(chain)] += 1
        table("%s: %.1f%%; first caller outside the library" % (title, 100.0 * n_in / total), callers)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--c"); ap.add_argument("--out"); ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--report"); ap.add_argument("--focus", nargs="*")
    ap.add_argument("--top", type=int, default=15)
    ap.add_argument("cmd", nargs="*")
    a = ap.parse_args()
    if a.report: report(a)
    else: sample(a)


if __name__ == "__main__":
    main()
