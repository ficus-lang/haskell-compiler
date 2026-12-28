#!/bin/bash
# REV-4 (docs/notes/STR-4-REVIEW.md): the runtime of STR-4 without a compiler.
#   rt/run.sh WORKDIR [BRANCH]
# 1. limit32.c on wasm32 (WASI_SDK_PATH, wasmtime): `a ++ b` that consumes a, for the sizes around the last 7 below 4 GB. Each run must end
#    with "out of memory"; `WRONG` or a trap is finding 2 of the note (`open`), which the fmn_size of ALLOC-FIX closes (`gone`).
#    dropview.c: finding 2, the object check of FMN_DROP_ALL on a view of a text with room (`open`).
# 2. BRANCH (fix/alloc1): the runtime of that branch with the files of STR-4 put in (fmn_strgrow*.h, the two changed lines of fmn_rt.h and
#    fmn_ustring.h): limit32 again, and test_strgrow, test_strgrow_mt with gcc, ASan + UBSan, FMN_DROP_ALL + FMN_CHECK and ThreadSanitizer.
# Run it inside one memory-limited scope of 10 GB (two texts of 1.43 GB each). Last line: `str4-review rt: N ok, M failures, K open`.
set -u; H=$(cd "$(dirname "$0")" && pwd); R=$(cd "$H/../../.." && pwd); W=$(realpath -m "$1"); B=${2:-}; mkdir -p "$W"; L="$W/lines"; : > "$L"
SDK=${WASI_SDK_PATH:-/opt/wasi-sdk}
limit() {   # limit NAME RUNTIME
  "$SDK/bin/clang" -w -O1 -ffp-contract=off -DFMN_RC -I"$2" "$H/limit32.c" -o "$W/limit-$1.wasm" -Wl,--max-memory=4294967296 || { echo "FAIL limit32 $1 does not build" >> "$L"; return; }
  for t in 3000 4294967251 4294967252 4294967255 4294967258 4294967259; do
    timeout 300 wasmtime run -W max-memory-size=4294967296 "$W/limit-$1.wasm" $t > "$W/limit.out" 2> "$W/limit.err"; x=$?
    if [ $t = 3000 ]; then if [ $x = 0 ] && grep -q '^ok$' "$W/limit.out"; then echo "ok   limit32 $1 $t: the append is right"; else echo "FAIL limit32 $1 $t: exit $x $(tail -c 200 "$W/limit.err")"; fi
    elif grep -q 'out of memory' "$W/limit.err"; then echo "ok   limit32 $1 $t: stops with out of memory"
    elif [ $x != 0 ] && ! grep -q 'WRONG' "$W/limit.out" && [ $t = 4294967251 ]; then echo "ok   limit32 $1 $t: stops, the allocation failed (exit $x)"
    else echo "open limit32 $1 $t: exit $x $(grep -m1 'WRONG' "$W/limit.out") $(grep -m1 -i 'error\|trap\|out of bounds' "$W/limit.err" | cut -c1-120)"; fi
  done >> "$L"; }
limit str4 "$R/runtime"
view() { gcc -std=c99 -w -ffp-contract=off -O1 -DFMN_RC -DFMN_DROP_ALL -I"$2" "$H/dropview.c" -o "$W/dropview-$1" -lm && "$W/dropview-$1" 2> /dev/null | sed "s/:/ dropview $1:/" >> "$L" || echo "FAIL dropview $1" >> "$L"; }
view str4 "$R/runtime"
if [ -n "$B" ]; then
  M="$W/merged"; rm -rf "$M"; mkdir -p "$M"; git -C "$R" archive "$B" runtime | tar -x -C "$M"
  cp "$R"/runtime/fmn_strgrow*.h "$R"/runtime/test_strgrow*.c "$M/runtime/"
  git -C "$R" diff 5ba440dda..perf/str4d -- runtime/fmn_rt.h runtime/fmn_ustring.h | (cd "$M" && patch -s -p1) || echo "FAIL the files of STR-4 do not go into $B" >> "$L"
  limit merged "$M/runtime"
  view merged "$M/runtime"
  C="-std=c99 -w -ffp-contract=off -DFMN_RC -I$M/runtime"
  t() { name=$1; src=$2; shift 2; if gcc $C "$@" "$M/runtime/$src.c" -o "$W/$name" -lm -pthread 2> "$W/$name.cc" && timeout 600 "$W/$name" > "$W/$name.out" 2> "$W/$name.err" && ! grep -q 'FAIL\|ERROR\|WARNING' "$W/$name.out" "$W/$name.err"; then echo "ok   merged $name"; else echo "FAIL merged $name: $(grep -m1 'FAIL\|ERROR\|WARNING\|error' "$W/$name.cc" "$W/$name.out" "$W/$name.err" | cut -c1-200)"; fi >> "$L"; }
  t strgrow test_strgrow -O1 -g & t strgrow_asan test_strgrow -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined -DFMN_NO_POOL; wait
  t strgrow_dropall test_strgrow -O1 -g -DFMN_DROP_ALL -DFMN_CHECK & t strgrow_mt test_strgrow_mt -O1 -g -DFMN_MT; wait
  t strgrow_mt_tsan test_strgrow_mt -O1 -g -DFMN_MT -fsanitize=thread & t strgrow_mt_check test_strgrow_mt -O1 -g -DFMN_MT -DFMN_CHECK; wait
fi
cat "$L"; echo "str4-review rt: $(grep -c '^ok' "$L") ok, $(grep -c '^FAIL' "$L") failures, $(grep -c '^open' "$L") open"
