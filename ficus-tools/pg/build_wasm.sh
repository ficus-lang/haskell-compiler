#!/bin/sh
# PG-MEASURE: the self-hosted compiler (stage 1's C, ficus-tests/t5/e1build.py) as a WASI command, with the clang flags of
# terminal/src/Wasm.hs (wasmFlags, linkFlags, stripFlags for a command) and the kernels of ficus-tools/t5/kernel that WASI can
# have (t5_io.c, t5_text.c, t5_repl.c unchanged, with wasm/include and wasm/pg_stubs.c); t5_http.c, t5_serve.c, t5_zlib.c and
# t5_assets.c are left out (pg_stubs.c).
#   STAGE1=$S/stage1 OUT=$S/wasm [SMALL=0] [OPT=FLAGS] [STACK=BYTES] [LINK_ONLY=1] sh ficus-tools/pg/build_wasm.sh
# PG-6: the flags of a page build (WASM-SIZE-1, terminal/src/WasmSize.hs), by default those of its --small: -Oz -DFIC_PAGE
# -DFIC_SMALL (with SMALL=0: -O2 -DFIC_PAGE, which also needs more of the engine's stack: rtfeldman/elm-css overflows node's
# default; docs/notes/PG-6.md); names stripped; wasm-opt -Oz without its memory packing pass.
# PG-1: STACK, the linker stack size (default 8 MB); LINK_ONLY=1 links the objects OUT has again (a stack size probe), no wasm-opt.
# Writes OUT/ficus.wasm, OUT/ficus.Oz.wasm (after wasm-opt, when emsdk's wasm-opt is there) and OUT/sizes.txt.
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STAGE1=${STAGE1:?}; OUT=${OUT:?}
SDK=${WASI_SDK_PATH:-/opt/wasi-sdk}
if [ "${SMALL:-1}" != 0 ]; then OPT=${OPT:--Oz -fno-jump-tables -DFIC_PAGE -DFIC_SMALL}; else OPT=${OPT:--O2 -fno-jump-tables -DFIC_PAGE}; fi
STACK=${STACK:-8388608}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
mkdir -p "$OUT"
FLAGS="--target=wasm32-wasip1 --sysroot=$SDK/share/wasi-sysroot -std=c99 -ffp-contract=off $OPT -DFIC_NO_BIG_STACK -w -I$ROOT/runtime"
K=$ROOT/ficus-tools/t5/kernel
[ -n "$LINK_ONLY" ] || for f in $K/t5_io.c $K/t5_text.c $K/t5_timings.c $K/t5_repl.c $ROOT/ficus-tools/pg/wasm/pg_stubs.c; do
  $CAP timeout 600 $SDK/bin/clang $FLAGS -I$ROOT/ficus-tools/pg/wasm/include -include pg_compat.h -c $f -o "$OUT/$(basename $f .c).o"
done
# REUSE=1: keep OUT/ficus-e1.o (8 minutes, 7.5 GB) when only the kernels changed
if [ -z "$LINK_ONLY" ] && { [ -z "$REUSE" ] || [ ! -f "$OUT/ficus-e1.o" ]; }; then
  /usr/bin/time -f "%U %S %M %e" -o "$OUT/clang.time" $CAP timeout 7200 $SDK/bin/clang $FLAGS -c "$STAGE1/project/ficus-e1.c" -o "$OUT/ficus-e1.o" 2> "$OUT/clang.log"
fi
$CAP timeout 1200 $SDK/bin/clang $FLAGS --no-wasm-opt -Wl,--stack-first -Wl,-z,stack-size=$STACK -Wl,--max-memory=4294967296 -Wl,--strip-all \
  "$OUT/ficus-e1.o" "$OUT/t5_io.o" "$OUT/t5_text.o" "$OUT/t5_timings.o" "$OUT/t5_repl.o" "$OUT/pg_stubs.o" -o "$OUT/ficus.wasm" -lm 2> "$OUT/link.log"
WO=${WASM_OPT:-$HOME/emsdk-main/upstream/bin/wasm-opt}
if [ -z "$LINK_ONLY" ] && [ -x "$WO" ]; then
  /usr/bin/time -f "%U %S %M %e" -o "$OUT/wasmopt.time" $CAP timeout 3600 "$WO" "$OUT/ficus.wasm" -Oz --skip-pass=memory-packing --enable-bulk-memory --enable-sign-ext \
    --enable-mutable-globals --enable-nontrapping-float-to-int --enable-multivalue --enable-reference-types -o "$OUT/ficus.Oz.wasm" 2> "$OUT/wasmopt.log" || echo "wasm-opt failed (see wasmopt.log)"
fi
cd "$OUT"
for w in ficus.wasm $([ -n "$LINK_ONLY" ] || echo ficus.Oz.wasm); do
  [ -f $w ] || continue
  echo "$w raw $(stat -c %s $w) gzip9 $(gzip -9c $w | wc -c) brotli11 $(brotli -q 11 -c $w | wc -c)"
done | tee sizes.txt
