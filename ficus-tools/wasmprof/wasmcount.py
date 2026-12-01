#!/usr/bin/env python3
"""W4 (docs/WASM-DESIGN.md section 5): static instruction counts per function of a .wasm, for the three hypotheses of
section 5: shadow stack traffic (global.get/global.set of __stack_pointer, global 0 in a wasi-sdk link), closure calls
(call_indirect), memory traffic (loads, stores), plus direct calls and br_table.

  wasmcount.py [--objdump PATH] FILE.wasm [FUNCTION ...]

Without FUNCTION names: every function with at least one load or store, largest first (top 15). Uses llvm-objdump -d
(wasi-sdk's, $WASI_SDK_PATH/bin/llvm-objdump, when wabt's wasm-objdump is not installed).
"""
import argparse, collections, os, re, subprocess, sys

COLS = ["insns", "load", "store", "sp.get", "sp.set", "call", "call_ind", "br_table"]


def functions(wasm, objdump):
    out = subprocess.run([objdump, "-d", wasm], capture_output=True, text=True, check=True).stdout
    funs, cur = {}, None
    for line in out.splitlines():
        m = re.match(r"^[0-9a-f]+ <(.+)>:$", line)
        if m:
            cur = funs.setdefault(m.group(1), collections.Counter()); continue
        if cur is None: continue
        parts = line.split("\t")
        if len(parts) < 2 or ":" not in parts[0]: continue   # "ADDR: BYTES", mnemonic, operands
        op = parts[1].strip()
        args = parts[2].split() if len(parts) > 2 else []
        if not op: continue
        cur["insns"] += 1
        if re.match(r"^[if](32|64)\.load", op): cur["load"] += 1
        elif re.match(r"^[if](32|64)\.store", op): cur["store"] += 1
        elif op == "global.get" and args[:1] == ["0"]: cur["sp.get"] += 1
        elif op == "global.set" and args[:1] == ["0"]: cur["sp.set"] += 1
        elif op == "call": cur["call"] += 1
        elif op == "call_indirect": cur["call_ind"] += 1
        elif op == "br_table": cur["br_table"] += 1
    return funs


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--objdump", default=os.path.join(os.environ.get("WASI_SDK_PATH", "/opt/wasi-sdk"), "bin", "llvm-objdump"))
    ap.add_argument("wasm")
    ap.add_argument("names", nargs="*")
    a = ap.parse_args()
    funs = functions(a.wasm, a.objdump)
    names = a.names or sorted((n for n, c in funs.items() if c["load"] + c["store"]), key=lambda n: -funs[n]["insns"])[:15]
    print("%-24s" % "function" + "".join("%9s" % c for c in COLS))
    for n in names:
        c = funs.get(n)
        if c is None: print("%-24s (not in the module: inlined?)" % n[:24]); continue
        print("%-24s" % n[:24] + "".join("%9d" % c[k] for k in COLS))
    return 0


if __name__ == "__main__":
    sys.exit(main())
