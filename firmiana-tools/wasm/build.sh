#!/bin/sh
# WASM spike (docs/WASM-SPIKE.md): generate C (--rc) and JS with a fmn binary for sieve, nbody and bintree,
# build native (gcc) and wasm32-wasi (clang), run native, wasmtime and node WASI, diff against targets/golden.
# usage: firmiana-tools/wasm/build.sh [WORKDIR]      (run the whole script under firmiana-tools/safe)
# env: WASI_SYSROOT (required: a wasi-libc sysroot for wasm32-wasi), FIRMIANA (default bin/elmficJD3), STACK (bytes, default 64 MB), CLANG, GCC
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(cd "$HERE/../../.." && pwd)            # FiccusDevel
W=${1:-${CLAUDE_CODE_TMPDIR:-/tmp}/wasm}; mkdir -p "$W"; W=$(cd "$W" && pwd)   # absolute: the steps below change directory
FIRMIANA=${FIRMIANA:-$TOP/bin/elmficJD3}
case $FIRMIANA in
  */*) [ -x "$FIRMIANA" ] || { echo "build.sh: FIRMIANA=$FIRMIANA is not an executable file" >&2; exit 2; }
       FIRMIANA=$(cd "$(dirname "$FIRMIANA")" && pwd)/$(basename "$FIRMIANA") ;;   # a relative path, made absolute before any cd
  *)   FIRMIANA=$(command -v "$FIRMIANA") || { echo "build.sh: FIRMIANA not found on PATH" >&2; exit 2; } ;;
esac
if [ -z "${WASI_SYSROOT:-}" ]; then
  echo "build.sh: set WASI_SYSROOT to a wasi-libc sysroot (the directory with include/ and lib/wasm32-wasi/)" >&2; exit 2
fi
SR=$WASI_SYSROOT
STACK=${STACK:-67108864}
CLANG=${CLANG:-clang}
GCC=${GCC:-gcc}
TG=$(cd -P "$HERE" && pwd -P)/../../targets
G=$TG/golden
mkdir -p "$W/src" "$W/out"

# Flags. -nodefaultlibs: clang's wasm32-wasi driver always links libclang_rt.builtins.a, which this toolchain lacks;
# these programs reference no builtin (checked with a bare wasm-ld link), so libc and libm are given by hand.
# --stack-first: clang 17 does not pass it; without it a stack overflow silently overwrites static data, with it it traps.
CFLAGS="-std=c99 -O2 -ffp-contract=off -fno-math-errno -fno-strict-aliasing"
WFLAGS="--target=wasm32-wasi --sysroot=$SR -DFMN_NO_BIG_STACK -nodefaultlibs -Wl,--stack-first -Wl,-z,stack-size=$STACK"

for spec in sieve:Sieve:sieve_plain nbody:NBody:nbody bintree:BinaryTrees:bintree; do
  p=${spec%%:*}; rest=${spec#*:}; m=${rest%%:*}; gold=$G/${rest#*:}.txt
  rm -rf "$W/src/$p"; mkdir -p "$W/src/$p"
  cp -r "$TG/elm/$p/elm.json" "$TG/elm/$p/src" "$TG/elm/$p/runner.js" "$W/src/$p/"
  sed -i 's/"0\.19\.1"/"0.19.3"/' "$W/src/$p/elm.json"
  ( cd "$W/src/$p" && "$FIRMIANA" make "src/$m.elm" --output="$W/out/$p.c" --rc >"$W/out/$p.gen.log" 2>&1 \
                   && "$FIRMIANA" make "src/$m.elm" --output="$p.js" >>"$W/out/$p.gen.log" 2>&1 )
  cd "$W/out"
  $GCC $CFLAGS "$p.c" -o "$p.native" -lm -lpthread
  $CLANG $CFLAGS $WFLAGS "$p.c" -o "$p.wasm" -lc -lm
  llvm-strip -o "$p.strip.wasm" "$p.wasm" 2>/dev/null || $CLANG $CFLAGS $WFLAGS -Wl,--strip-all "$p.c" -o "$p.strip.wasm" -lc -lm
  gzip -9 -c "$p.strip.wasm" >"$p.strip.wasm.gz"
  hows="native wasmtime node js"
  if [ -n "${WASM_OPT:-}" ]; then           # optional: path to binaryen wasm-opt; adds -O3 builds
    "$WASM_OPT" -O3 --strip-debug "$p.wasm" -o "$p.opt.wasm"
    gzip -9 -c "$p.opt.wasm" >"$p.opt.wasm.gz"
    echo "$p wasm-opt sizes: opt=$(stat -c%s "$p.opt.wasm") gzip=$(stat -c%s "$p.opt.wasm.gz")"
    hows="$hows wasmtime-opt node-opt"
  fi
  for how in $hows; do
    case $how in
      native)   ./"$p.native" ;;
      wasmtime) wasmtime run "$p.wasm" ;;
      node)     node --no-warnings "$HERE/run_wasi.mjs" "$p.wasm" ;;
      wasmtime-opt) wasmtime run "$p.opt.wasm" ;;
      node-opt)     node --no-warnings "$HERE/run_wasi.mjs" "$p.opt.wasm" ;;
      js)       ( cd "$W/src/$p" && node runner.js ) ;;
    esac >"$p.$how.out" 2>"$p.$how.err" && rc=0 || rc=$?
    if sed 's/: ()$//' "$p.$how.out" | cmp -s - "$gold"; then r=SAME; else r=DIFF; fi
    echo "$p $how exit=$rc $r"
  done
  echo "$p sizes: wasm=$(stat -c%s "$p.wasm") stripped=$(stat -c%s "$p.strip.wasm") gzip=$(stat -c%s "$p.strip.wasm.gz") native=$(stat -c%s "$p.native")"
done
