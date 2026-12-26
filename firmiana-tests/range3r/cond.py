#!/usr/bin/env python3
"""cond.py -- RANGE-3 review: the conditions that the compiler really writes, against exact arithmetic.

Makes one program with a loop per (type of the elements, step, offsets, one or two vectors), takes the condition of each fast loop (`int rg_fast = ..`) out
of the generated C into a function of its own, and calls it with states and lengths at their extremes (vectors are headers with a length and
no elements). The truth is computed in 128 bits: k >= 1, not whole, every index of every turn in range, no element outside its type (nor, for
Word64, above the greatest Int). The condition must be equal to it, under UBSan. --target wasm: the same C through wasmtime (32 bit sizes).

  python3 firmiana-tests/range3r/cond.py --elm BIN --elm-home DIR [--wasm]
"""
import argparse, os, re, subprocess, sys, tempfile, shutil
import run as R

M63 = 2 ** 63 - 1
TYPES = {"Int": (64, 1, [1, -1, 3, -3, 2**62, M63, -M63]), "Int64": (64, 1, [1, -2, M63, -M63]), "Int8": (8, 1, [1, -1, 3, 127, -127, -128]),
         "Int32": (32, 1, [1, -1, 2**31 - 1, -2**31]), "Word8": (8, 0, [1, 3, 128, 255]), "Word32": (32, 0, [1, 5, 2**31, 2**32 - 1]),
         "Word64": (64, 0, [1, 3, 2**62, M63])}
OFFS = [([0], None), ([-1, 2], None), ([2**31], None), ([-2**31], None), ([2**31, -2**31], None), ([0], [-3]), ([1], [4]), ([-2**31], [2**31])]


def programs():
    for t, (bits, sg, steps) in TYPES.items():
        for st in steps: yield program([(t, bits, sg, st, a, b) for a, b in OFFS])


def program(specs):
    out = []
    for t, st in {(s[0], s[3]) for s in specs}:
            for n, (_, bits, sg, _, a, b) in enumerate(specs):
                lit = str(st) if t == "Int" else "%s.fromInt %d" % (t, st)
                ix = "i" if t == "Int" else "%s.toInt i" % t
                rng = "lo .. hi" if st == 1 else "lo .. %s .. hi" % lit
                get = lambda c, v: "Maybe.withDefault 1 (Vector.get (%s + %d) %s)" % (ix, c, v)
                terms = [get(c, "va") for c in a] + [get(c, "vb") for c in (b or [])]
                out.append("f%d : %s -> %s -> Vector Int -> Vector Int -> Int\nf%d lo hi va vb =\n    %s |> Iter.foldl (\\i s -> s * 31 + %d + (%s)) 0\n"
                           % (n, t, t, n, rng, 7000000 + n, " - ".join("(%s)" % x for x in terms)))
    calls = ["f%d %s %s v v" % (n, *(("0", "1") if s[0] == "Int" else ("(%s.fromInt 0)" % s[0], "(%s.fromInt 1)" % s[0]))) for n, s in enumerate(specs)]
    src = "module Main exposing (main)\n\n" + "".join("import %s exposing (%s)\n" % (t, t) for t in sorted({s[0] for s in specs}) if t != "Int") \
        + "import Iter\nimport Vector exposing (Vector)\n\n\n" + "\n\n".join(out) + "\n\nresults : Vector Int -> List Int\nresults v =\n    List.concat\n        [ " \
        + "\n        , ".join("[ " + ", ".join(calls[i:i + 8]) + " ]" for i in range(0, len(calls), 8)) + "\n        ]\n\n\n" + R.MAIN % '[ show "r" (results (Vector.fromList [ 1, 2, 3 ])) ]'
    return src, specs


HARNESS = """
typedef __int128 xl;
static long n_calls, n_true;
static fmn_vector fakeA, fakeB;
static int truth(int bits, int sg, xl k, int w, xl raw, xl step, xl la, xl alo, xl ahi, int two, xl lb, xl blo, xl bhi) {
  xl tmin = sg ? -((xl)1 << (bits - 1)) : 0, tmax = sg ? ((xl)1 << (bits - 1)) - 1 : ((xl)1 << bits) - 1, last = raw + (k - 1) * step, lo, hi;
  if (tmax > INT64_MAX) tmax = INT64_MAX;
  if (k < 1 || w) return 0;
  if (raw < tmin || raw > tmax || last < tmin || last > tmax) return 0;
  lo = raw < last ? raw : last; hi = raw < last ? last : raw;
  if (lo + alo < 0 || hi + ahi >= la) return 0;
  if (two && (lo + blo < 0 || hi + bhi >= lb)) return 0;
  return 1;
}
"""


def harness(c, specs):
    funcs, calls, found = [], [], set()
    for m in re.finditer(r"^/\* c\d+ [^\n]*\nstatic \w+ (f\d+_\w+)\(([^)]*)\) \{\n  int64_t rg_x = ([^\n]*);\n  int rg_fast = ([^\n]*);\n", c, re.M):
        at = c.index("\n  if (__builtin_expect(rg_fast, 1)) {  /* range guard: %s without" % m[1], m.start()); fast = c[at:c.index("\n  }\n", at)]
        nums = {int(x) - 7000000 for x in re.findall(r"INT64_C\((70\d{5})\)", fast)}
        assert len(nums) == 1, (m[1], nums)
        n = nums.pop(); found.add(n)
        t, bits, sg, st, a, b = specs[n]
        assert "v_step" not in m[2] or (" == " in m[4])
        params = [p.strip().rsplit(" ", 1) for p in m[2].split(",")]
        args = []
        for ty, name in params:
            if ty == "fmn_s_iie": args.append("s")
            elif ty == "fmn_ref": args.append("&fakeB.h" if "vb" in name else "&fakeA.h")
            elif "step" in name: args.append("%dLL" % specs[0][3])
            else: args.append("0")
        unused = "".join("(void)%s; " % n2 for _, n2 in params)
        funcs.append("static int cond_%d(%s) { int64_t rg_x = %s; %sreturn (%s); }" % (n, m[2], m[3], unused, m[4]))
        bb = b or [0]
        calls.append("case %d: got = cond_%d(%s); want = truth(%d, %d, k, w, %s, (xl)%dLL, la, %dLL, %dLL, %d, lb, %dLL, %dLL); break;"
                     % (n, n, ", ".join(args), bits, sg, "(xl)(uint64_t)x" if not sg else "(xl)x", st, min(a), max(a), 1 if b else 0, min(bb), max(bb)))
    ks = "0, 1, 2, 3, 4, 5, 9, 43, 86, 127, 128, 255, 256, 2147483647LL, 2147483648LL, 4294967296LL, (1LL << 62) - 1, 1LL << 62, INT64_MAX - 1, INT64_MAX, -1, INT64_MIN"
    lens = "0, 1, 2, 3, 4, 5, 8, 127, 128, 129, 256, 257, 2147483647LL, 2147483648LL, 2147483649LL, 2147483652LL, 4294967295LL, 4294967296LL, 4294967300LL, (1LL << 62) - 1"
    pts = [0, 127, 128, 255, 2**31, 2**32 - 1, 2**32, 2**62, 2**62 - 2**31, M63, -2**31, -2**63, -128]
    xs = sorted({p + d for p in pts for d in range(-5, 6) if -2**63 <= p + d <= M63})
    main = """
int main(void) {
  static const int64_t K[] = { %s }, L[] = { %s }, X[] = { %s };
  static const int T[] = { %s };
  size_t ti, ki, li, lj, xi; int w;
  for (ti = 0; ti < sizeof T / sizeof *T; ti++) for (ki = 0; ki < sizeof K / sizeof *K; ki++) for (li = 0; li < sizeof L / sizeof *L; li++)
  for (lj = 0; lj < sizeof L / sizeof *L; lj += 1) for (xi = 0; xi < sizeof X / sizeof *X; xi++) for (w = 0; w < 2; w++) {
    int64_t k = K[ki], x = X[xi], la = L[li], lb = L[lj]; int got = 0, want = 0; fmn_s_iie s;
    if (w && (ki + li + lj + xi) %% 7) continue;
    if (!fits(T[ti], x) || (!two(T[ti]) && lj)) continue;
    s.f0 = k; s.f1 = x; s.f2 = (uint8_t)w; fakeA.len = la; fakeB.len = lb;
    switch (T[ti]) { %s }
    n_calls++; n_true += got;
    if (got != want) { printf("DIFFER spec %%d k %%lld x %%lld len %%lld %%lld whole %%d: condition %%d, truth %%d\\n", T[ti], (long long)k, (long long)x, (long long)la, (long long)lb, w, got, want); return 1; }
  }
  printf("cond: %%d conditions, %%ld calls, %%ld true, all equal to exact arithmetic\\n", (int)(sizeof T / sizeof *T), n_calls, n_true);
  return 0;
}
""" % (ks, lens, ", ".join("INT64_MIN" if x == -2**63 else "%dLL" % x for x in xs), ", ".join(map(str, sorted(found))), "\n      ".join(calls))
    fits = "static int fits(int t, int64_t x) { switch (t) {" + " ".join(
        "case %d: return %s;" % (n, "1" if specs[n][1] == 64 else "x >= %dLL && x <= %dLL" % ((-2**(specs[n][1] - 1), 2**(specs[n][1] - 1) - 1) if specs[n][2] else (0, 2**specs[n][1] - 1))) for n in sorted(found)) + " } return 0; }\n" \
        + "static int two(int t) { switch (t) {" + " ".join("case %d:" % n for n in sorted(found) if specs[n][5]) + " return 1; } return 0; }\n"
    c2 = re.sub(r"^int main\(", "int firmiana_main(", c, flags=re.M)
    return c2 + HARNESS + "\n".join(funcs) + "\n" + fits + main, found


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--wasm", action="store_true"); ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    work = tempfile.mkdtemp(prefix="range3r-cond-")
    total = true = failed = 0; missing = []
    for j, (src, specs) in enumerate(programs()):
        d, rc, msg = R.compile_c(a.elm, a.elm_home, work, "Cond%d" % j, "on", src, {"FIRMIANA_KNOWN_STATS": "1"})
        if rc: print(msg[-2000:]); sys.exit(1)
        h, found = harness(open(os.path.join(d, "main.c")).read(), specs)
        missing += [specs[n][0:1] + specs[n][3:] for n in range(len(specs)) if n not in found]
        if not found: continue
        open(os.path.join(d, "h.c"), "w").write(h)
        if a.wasm:
            cc = [os.path.join(os.environ["WASI_SDK_PATH"], "bin", "clang"), "--target=wasm32-wasip1", "-fsanitize=undefined", "-fsanitize-trap=undefined", "-std=gnu11", "-DFMN_NO_BIG_STACK", "-O2", "-w", "h.c", "-o", "h.wasm"]; cmd = ["wasmtime", "h.wasm"]
        else:
            cc = ["gcc", "-std=gnu11", "-O1", "-w", "-fsanitize=undefined", "-fno-sanitize-recover=undefined", "h.c", "-o", "h", "-lm", "-lpthread"]; cmd = ["./h"]
        p = subprocess.run(R.cap(300) + cc, cwd=d, capture_output=True, text=True)
        if p.returncode: print(p.stderr[-2000:]); print("kept", work); sys.exit(1)
        q = subprocess.run(R.cap(900) + cmd, cwd=d, capture_output=True, text=True)
        if q.returncode: failed += 1; print("FAIL", specs[0][0], specs[0][3], q.stdout, q.stderr[-1500:]); continue
        m = re.search(r"cond: \d+ conditions, (\d+) calls, (\d+) true", q.stdout)
        total += int(m[1]); true += int(m[2])
    n = sum(1 for _, s in programs() for _ in s)
    print("cond: %d of %d loops guarded, %d calls, %d true, %d programs differ from exact arithmetic" % (n - len(missing), n, total, true, failed))
    print("not guarded: %s" % missing)
    if not a.keep: shutil.rmtree(work)
    sys.exit(1 if failed or n == len(missing) else 0)


if __name__ == "__main__": main()
