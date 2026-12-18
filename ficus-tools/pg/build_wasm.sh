#!/bin/sh
# PG-MEASURE: the self-hosted compiler (stage 1's C, ficus-tests/t5/e1build.py) as a WASI command, with the clang flags of
# terminal/src/Wasm.hs (wasmFlags, linkFlags, stripFlags for a command) and the kernels of ficus-tools/t5/kernel that WASI can
# have (t5_io.c, t5_text.c, t5_repl.c unchanged, with wasm/include and wasm/pg_stubs.c); t5_http.c, t5_serve.c, t5_zlib.c and
# t5_assets.c are left out (pg_stubs.c).
#   STAGE1=$S/stage1 OUT=$S/wasm [OPT="-O2 -fno-jump-tables"] sh ficus-tools/pg/build_wasm.sh
# Writes OUT/ficus.wasm, OUT/ficus.Oz.wasm (wasm-opt -Oz, when emsdk's wasm-opt is there) and OUT/sizes.txt.
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STAGE1=${STAGE1:?}; OUT=${OUT:?}
SDK=${WASI_SDK_PATH:-/opt/wasi-sdk}
OPT=${OPT:--O2 -fno-jump-tables}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
mkdir -p "$OUT"
FLAGS="--target=wasm32-wasip1 --sysroot=$SDK/share/wasi-sysroot -std=c99 -ffp-contract=off $OPT -DFIC_NO_BIG_STACK -w -I$ROOT/runtime"
K=$ROOT/ficus-tools/t5/kernel
for f in $K/t5_io.c $K/t5_text.c $K/t5_repl.c $ROOT/ficus-tools/pg/wasm/pg_stubs.c; do
  $CAP timeout 600 $SDK/bin/clang $FLAGS -I$ROOT/ficus-tools/pg/wasm/include -include pg_compat.h -c $f -o "$OUT/$(basename $f .c).o"
done
# REUSE=1: keep OUT/ficus-e1.o (8 minutes, 7.5 GB) when only the kernels changed
if [ -z "$REUSE" ] || [ ! -f "$OUT/ficus-e1.o" ]; then
  /usr/bin/time -f "%U %S %M %e" -o "$OUT/clang.time" $CAP timeout 7200 $SDK/bin/clang $FLAGS -c "$STAGE1/project/ficus-e1.c" -o "$OUT/ficus-e1.o" 2> "$OUT/clang.log"
fi
$CAP timeout 1200 $SDK/bin/clang $FLAGS -Wl,--stack-first -Wl,-z,stack-size=8388608 -Wl,--max-memory=4294967296 -Wl,--strip-debug \
  "$OUT/ficus-e1.o" "$OUT/t5_io.o" "$OUT/t5_text.o" "$OUT/t5_repl.o" "$OUT/pg_stubs.o" -o "$OUT/ficus.wasm" -lm 2> "$OUT/link.log"
WO=${WASM_OPT:-$HOME/emsdk-main/upstream/bin/wasm-opt}
if [ -x "$WO" ]; then
  /usr/bin/time -f "%U %S %M %e" -o "$OUT/wasmopt.time" $CAP timeout 3600 "$WO" -Oz "$OUT/ficus.wasm" -o "$OUT/ficus.Oz.wasm" 2> "$OUT/wasmopt.log" || echo "wasm-opt failed (see wasmopt.log)"
fi
cd "$OUT"
for w in ficus.wasm ficus.Oz.wasm; do
  [ -f $w ] || continue
  echo "$w raw $(stat -c %s $w) gzip9 $(gzip -9c $w | wc -c) brotli11 $(brotli -q 11 -c $w | wc -c)"
done | tee sizes.txt
