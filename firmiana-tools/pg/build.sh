#!/bin/sh
# PG-1: the self-hosted compiler of this tree as a WASI command for the online playground, with its package bundle (docs/notes/PG-1.md).
# PG-SMALL: of it, `make` to JavaScript only (terminal/src/PageMain.hs; build_wasm.sh).
#   S=/scratch FIRMIANA=/abs/compiler-of-this-commit sh firmiana-tools/pg/build.sh      from a clean worktree (stage 1 is built: ~7 min, 6.9 GB)
#   S=/scratch STAGE1=/dir/of/a/stage1 sh firmiana-tools/pg/build.sh                 from a stage 1 already made (fixedpoint.py's WORK/stage1)
# Optional: OUT (default $S/pg), STACK (linker stack size, default below: PG-1 section 3), WASM_OPT (binaryen's wasm-opt; default the
# one of the emsdk checkout ~/emsdk-main, binaryen version_123; none: no fmn.Oz.wasm), WASI_SDK_PATH (default /opt/wasi-sdk).
# Steps: stage1.sh (HIE files, t5, e1build.py: the translated sources and their C), build_wasm.sh (clang of wasi-sdk with the flags
# of terminal/src/Wasm.hs: ~8 min, 7.5 GB), wasm-opt -Oz (~35 s), then the bundle: the WASM compiler builds the packages of the
# counter (elm/core, json, browser, html, virtual-dom and the two that elm/browser needs, time and url) in pg_run.mjs's in-memory
# file system, and that home, artifacts included, is the prebuilt bundle. Output (OUT):
#   fmn.wasm, fmn.Oz.wasm         the compiler (-O2), and after wasm-opt -Oz (the one to serve)
#   pg_wasi.mjs                       the WASI host with the in-memory file system (web/pg_wasi.mjs)
#   bundle/home-src.tar               the packages' sources, elm.json and registry.dat (a cold cache)
#   bundle/home-prebuilt.tar          the same with the artifacts the WASM compiler wrote
#   bundle/app.tar, bundle/apperr.tar the counter and a type error
#   SHA256SUMS, sizes.txt             raw, gzip -9, brotli -q 11
# Every program runs under systemd-run (MemoryMax=10G, no swap) and timeout; heavy steps wait for 8 GB available.
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
P=$ROOT/firmiana-tools/pg
S=${S:?set S to a scratch directory}
OUT=${OUT:-$S/pg}
STACK=${STACK:-4194304}     # PG-2: 4 MB (any program that imports Vector needs 2.05 MB; PG-1 had 2 MB: 1,920 KB passes the cold package build)
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
wait_mem() {
  while [ "$(free -m | awk '/^Mem:/{print $7}')" -lt 8192 ]; do echo "waiting for 8 GB available ($(date +%T))"; sleep 60; done
}
mkdir -p "$OUT"
if [ -z "$STAGE1" ]; then
  FIRMIANA=${FIRMIANA:?set FIRMIANA (the Haskell compiler of this commit) or STAGE1} S=$S sh "$P/stage1.sh"
  STAGE1=$S/stage1
fi
# the C must come from a Kernel.Builder with one self tail recursive write (PG-1): the old pair needs > 16 MB of wasm stack
B=$STAGE1/project/src/Kernel/Builder.fmn
if grep -q "^writeLater " "$B"; then echo "build.sh: $B has writeLater (a stage 1 from before PG-1)" >&2; exit 1; fi
# a stage 1 of a tree with uncommitted changes has a "+dirty" stamp: Firmiana.CacheStamp then stamps caches with the executable's
# path, size and time, and WASI has no executable path (getExecutablePath: invalid argument while building elm/core)
if grep -qE '[0-9a-f]{7,}\+dirty' "$STAGE1/project/firmiana-e1.c"; then
  echo "build.sh: $STAGE1 was made from a tree with uncommitted changes (+dirty stamp); commit, then build again" >&2; exit 1; fi
wait_mem
STAGE1=$STAGE1 OUT=$OUT/build STACK=$STACK sh "$P/build_wasm.sh"
cp "$OUT/build/fmn.wasm" "$OUT/fmn.wasm"
SERVE=$OUT/fmn.wasm
if [ -f "$OUT/build/fmn.Oz.wasm" ]; then cp "$OUT/build/fmn.Oz.wasm" "$OUT/fmn.Oz.wasm"; SERVE=$OUT/fmn.Oz.wasm; fi
cp "$P/web/pg_wasi.mjs" "$OUT/pg_wasi.mjs"
# the bundle
rm -rf "$OUT/bundle" "$OUT/tmp"; mkdir -p "$OUT/bundle" "$OUT/tmp"
python3 -c "import sys; sys.path.insert(0, '$P'); import pg_home; pg_home.make('$OUT/tmp/home-src', False)"
$CAP timeout 600 node "$P/web/pg_run.mjs" --wasm "$SERVE" --home "$OUT/tmp/home-src" --proj "$P/app" --modes cold,prebuilt \
  --save-home "$OUT/tmp/home-prebuilt" --out "$OUT/tmp/run" --stack "$STACK" > "$OUT/tmp/run.json"
python3 - "$OUT" <<'EOF'
import json, sys
r = json.load(open(sys.argv[1] + "/tmp/run.json"))
bad = [m for m in ("cold", "prebuilt") if r[m]["exit"] != 0]
if bad: sys.exit("build.sh: the WASM compiler failed on the counter (%s): %s" % (bad, r[bad[0]]["said"][-800:]))
EOF
python3 - "$OUT" "$P" <<'EOF'
import os, sys
sys.path.insert(0, sys.argv[2]); import pg_bundle
out = sys.argv[1]
for name, src in (("home-src", out + "/tmp/home-src"), ("home-prebuilt", out + "/tmp/home-prebuilt"),
                  ("app", sys.argv[2] + "/app"), ("apperr", sys.argv[2] + "/apperr")):
    pg_bundle.tar(src, os.path.join(out, "bundle", name + ".tar"))
EOF
rm -rf "$OUT/tmp"
cd "$OUT"
for f in fmn.wasm fmn.Oz.wasm pg_wasi.mjs bundle/home-src.tar bundle/home-prebuilt.tar bundle/app.tar bundle/apperr.tar; do
  [ -f $f ] || continue
  echo "$f raw $(stat -c %s $f) gzip9 $(gzip -9c $f | wc -c) brotli11 $(brotli -q 11 -c $f | wc -c)"
done | tee sizes.txt
sha256sum fmn.wasm $( [ -f fmn.Oz.wasm ] && echo fmn.Oz.wasm) pg_wasi.mjs bundle/*.tar > SHA256SUMS
echo "build.sh: $OUT (stack $STACK)"
