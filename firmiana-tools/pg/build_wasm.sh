#!/bin/sh
# PG-SMALL (docs/notes/PG-SMALL.md): the module is the page's compiler, terminal/src/PageMain.hs (`make` to JavaScript only):
# its C is OUT/firmiana-page.c, made here from stage 1's translated sources by stage 1's firmiana-e1 (so FIRMIANA_NO_KNOWN=1 and
# the like reach the page's build only). FULL=1: stage 1's C, the whole self-hosted compiler (the page before PG-SMALL).
# PG-MEASURE: the self-hosted compiler (stage 1's C, firmiana-tests/t5/e1build.py) as a WASI command, with the clang flags of
# terminal/src/Wasm.hs (wasmFlags, linkFlags, stripFlags for a command) and the kernels of firmiana-tools/t5/kernel that WASI can
# have (t5_io.c, t5_text.c, t5_repl.c unchanged, with wasm/include and wasm/pg_stubs.c); t5_http.c, t5_serve.c, t5_zlib.c and
# t5_assets.c are left out (pg_stubs.c).
#   STAGE1=$S/stage1 OUT=$S/wasm [FULL=1] [SMALL=0] [OPT=FLAGS] [STACK=BYTES] [LINK_ONLY=1] sh firmiana-tools/pg/build_wasm.sh
# PG-6: the flags of a page build (WASM-SIZE-1, terminal/src/WasmSize.hs), by default those of its --small: -Oz -DFMN_PAGE
# -DFMN_SMALL (with SMALL=0: -O2 -DFMN_PAGE, which also needs more of the engine's stack: rtfeldman/elm-css overflows node's
# default; docs/notes/PG-6.md); names stripped; wasm-opt -Oz without its memory packing pass.
# PG-1: STACK, the linker stack size (default 8 MB); LINK_ONLY=1 links the objects OUT has again (a stack size probe), no wasm-opt.
# Writes OUT/fmn.wasm, OUT/fmn.Oz.wasm (after wasm-opt, when emsdk's wasm-opt is there) and OUT/sizes.txt.
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
STAGE1=${STAGE1:?}; OUT=${OUT:?}
SDK=${WASI_SDK_PATH:-/opt/wasi-sdk}
if [ "${SMALL:-1}" != 0 ]; then OPT=${OPT:--Oz -fno-jump-tables -DFMN_PAGE -DFMN_SMALL}; else OPT=${OPT:--O2 -fno-jump-tables -DFMN_PAGE}; fi
STACK=${STACK:-8388608}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd); STAGE1=$(cd "$STAGE1" && pwd)
FLAGS="--target=wasm32-wasip1 --sysroot=$SDK/share/wasi-sysroot -std=c99 -ffp-contract=off -fno-math-errno -fno-strict-aliasing $OPT -DFMN_NO_BIG_STACK -w -I$ROOT/runtime"
K=$ROOT/firmiana-tools/t5/kernel
[ -n "$LINK_ONLY" ] || for f in $K/t5_io.c $K/t5_text.c $K/t5_timings.c $K/t5_repl.c $ROOT/firmiana-tools/pg/wasm/pg_stubs.c; do
  $CAP timeout 600 $SDK/bin/clang $FLAGS -I$ROOT/firmiana-tools/pg/wasm/include -include pg_compat.h -c $f -o "$OUT/$(basename $f .c).o"
done
# REUSE=1: keep OUT/firmiana-e1.o (8 minutes, 7.5 GB) when only the kernels changed
if [ -z "$LINK_ONLY" ] && { [ -z "$REUSE" ] || [ ! -f "$OUT/firmiana-e1.o" ]; }; then
  CFILE=$STAGE1/project/firmiana-e1.c
  if [ -z "$FULL" ]; then
    CFILE=$OUT/firmiana-page.c
    while [ "$(free -m | awk '/^Mem:/{print $7}')" -lt 8192 ]; do echo "waiting for 8 GB available ($(date +%T))"; sleep 60; done
    # a fresh copy of stage 1's translated sources and a fresh package home, as fixedpoint.py makes stage 2
    rm -rf "$OUT/page-project" "$OUT/home-bytes"
    H=$($CAP timeout 300 python3 -c "import sys; sys.path.insert(0, '$ROOT/firmiana-tools/t5/check'); import kernels; kernels.project('$OUT/page-project', ['$STAGE1/translated', '$STAGE1/lib']); print(kernels.home('$OUT'))")
    (cd "$OUT/page-project" && /usr/bin/time -f "%U %S %M %e" -o "$OUT/pagec.time" $CAP timeout 3600 env -u FIRMIANA_HOME FIRMIANA_SELFHOST=1 \
       FIRMIANA_SPLIT_C=0 ELM_HOME="$H" "$STAGE1/project/firmiana-e1" make src/Terminal/PageMain.fmn --output="$CFILE") > "$OUT/pagec.log" 2>&1 \
      || { tail -20 "$OUT/pagec.log"; echo "build_wasm.sh: no C of PageMain (see $OUT/pagec.log)"; exit 1; }
  fi
  /usr/bin/time -f "%U %S %M %e" -o "$OUT/clang.time" $CAP timeout 7200 $SDK/bin/clang $FLAGS -c "$CFILE" -o "$OUT/firmiana-e1.o" 2> "$OUT/clang.log"
fi
$CAP timeout 1200 $SDK/bin/clang $FLAGS --no-wasm-opt -Wl,--stack-first -Wl,-z,stack-size=$STACK -Wl,--max-memory=4294967296 -Wl,--strip-all \
  "$OUT/firmiana-e1.o" "$OUT/t5_io.o" "$OUT/t5_text.o" "$OUT/t5_timings.o" "$OUT/t5_repl.o" "$OUT/pg_stubs.o" -o "$OUT/fmn.wasm" -lm 2> "$OUT/link.log"
WO=${WASM_OPT:-$HOME/emsdk-main/upstream/bin/wasm-opt}
if [ -z "$LINK_ONLY" ] && [ -x "$WO" ]; then
  /usr/bin/time -f "%U %S %M %e" -o "$OUT/wasmopt.time" $CAP timeout 3600 "$WO" "$OUT/fmn.wasm" -Oz --skip-pass=memory-packing --enable-bulk-memory --enable-sign-ext \
    --enable-mutable-globals --enable-nontrapping-float-to-int --enable-multivalue --enable-reference-types -o "$OUT/fmn.Oz.wasm" 2> "$OUT/wasmopt.log" || echo "wasm-opt failed (see wasmopt.log)"
fi
cd "$OUT"
for w in fmn.wasm $([ -n "$LINK_ONLY" ] || echo fmn.Oz.wasm); do
  [ -f $w ] || continue
  echo "$w raw $(stat -c %s $w) gzip9 $(gzip -9c $w | wc -c) brotli11 $(brotli -q 11 -c $w | wc -c)"
done | tee sizes.txt
