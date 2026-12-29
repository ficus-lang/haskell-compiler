#!/bin/sh
# pgsmall_measure.sh (PG-SMALL, docs/notes/PG-SMALL.md): the builds, figures and acceptance, as one night queue step
# (run:firmiana-tests/pg/pgsmall_measure.sh), or by hand:  [S=/scratch] sh firmiana-tests/pg/pgsmall_measure.sh
# It takes the gate lock itself (exclusive; already held under nq/run.sh). From a clean worktree of feat/pg-small:
#   the Haskell compiler (cabal), kept as <workspace>/bin/elmficPGSMALL and recorded in bin/BUILDS.txt;
#   stage 1 of this tree and of integ/dec39 (BASE, unpacked in S), and whether their C of SelfMain is byte for byte the same
#   (it is the C of the native and the normal WASM fmn);
#   the page's module three times: before (BASE), after, after with FIRMIANA_NO_KNOWN=1; sizes and instruction counts;
#   with the "after" module (Known on): the trial dist/, pgpkgs over all 122 packages, pg_check.py, and every online suite
#   in Chrome, Firefox and WebKit.
# The figures go to <workspace>/results/pgsmall/summary.txt, the logs to results/pgsmall/logs. Exit 1 on a failure.
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
[ -n "$PGSMALL_LOCKED" ] || exec env PGSMALL_LOCKED=1 bash "$ROOT/firmiana-tests/gatelock.sh" run -x pgsmall sh "$ROOT/firmiana-tests/pg/pgsmall_measure.sh"
BASE=38275bcb6
W=$(dirname "$ROOT")
S=${S:-${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/pgsmall-run}
RES=$W/results/pgsmall
OUT=$RES/dist
LOGS=$RES/logs
SUM=$RES/summary.txt
T=$ROOT/firmiana-tools/pg/page/test
BROWSERS=chrome,firefox,webkit
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
export WASI_SDK_PATH=${WASI_SDK_PATH:-/opt/wasi-sdk}
export FMN_STRICT_CHECKS=1     # as gates.sh
rm -rf "$S" "$LOGS" "$SUM" "$RES/wasm" "$OUT"
mkdir -p "$S/tmp" "$LOGS" "$RES/wasm"
: > "$S/pages.status"
export TMPDIR=$S/tmp
cd "$ROOT" || exit 2
failed=0

say() { echo "$*" | tee -a "$SUM"; }
wait_mem() {
  while [ "$(free -m | awk '/^Mem:/{print $7}')" -lt 8192 ]; do echo "waiting for 8 GB available ($(date +%T))"; sleep 60; done
}
# run NAME TIMEOUT CMD...: CMD capped, its output in LOGS/NAME.txt, its exit status in the summary when it is not 0
run() {
  n=$1; t=$2; shift 2
  echo "pgsmall: $n ($(date +%T))"
  wait_mem
  $CAP timeout "$t" "$@" > "$LOGS/$n.txt" 2>&1; rc=$?
  [ $rc -eq 0 ] || { failed=1; say "FAILED: $n exit $rc ($LOGS/$n.txt): $(tail -1 "$LOGS/$n.txt" | cut -c1-200)"; }
  return $rc
}
# page NAME TIMEOUT CMD...: a page suite, also counted by pg_counts.py
page() {
  run "$@"; rc=$?
  echo "$1 $rc $LOGS/$1.txt" >> "$S/pages.status"
  return $rc
}
# served PORT DIR CMD...: CMD while pg_serve.py serves DIR on PORT (the POST stops the server)
served() {
  port=$1; dir=$2; shift 2
  $CAP timeout 2400 python3 "$ROOT/firmiana-tools/pg/web/pg_serve.py" "$dir" "$S/served-$port.json" "$port" > "$LOGS/serve-$port.txt" 2>&1 &
  sleep 1
  "$@"; rc=$?
  curl -s -X POST --data '[]' "http://127.0.0.1:$port/result" > /dev/null
  wait
  return $rc
}
done_() {
  rm -rf "$S/after/hie" "$S/after/hie-dist" "$S/base"
  say ""; say "pgsmall: $([ $failed -eq 0 ] && echo passed || echo FAILED) at $(git rev-parse --short=9 HEAD), $(date '+%F %T')"
  exit $failed
}

say "PG-SMALL: $(git rev-parse --short=9 HEAD) against integ/dec39 $BASE"

# the Haskell compiler (its compiler/, builder/ and runtime are BASE's: the branch changes terminal/src only)
run build 7200 sh -c 'sh firmiana-tests/stamp.sh && cabal -j1 build --offline exe:fmn --ghc-options="+RTS -M6g -RTS" && cp "$(cabal list-bin --offline -v0 exe:fmn)" "$1"' sh "$W/bin/elmficPGSMALL" || done_
B=$W/bin/elmficPGSMALL
echo "elmficPGSMALL: $(git symbolic-ref --short -q HEAD || echo detached) $(git rev-parse --short=9 HEAD), built by firmiana-tests/pg/pgsmall_measure.sh; GHC -j1 -M6g; $(date +%F); sha256 $(sha256sum "$B" | cut -c1-16)" >> "$W/bin/BUILDS.txt"

# stage 1, here and of BASE (BASE unpacked beside links to the parts of the workspace that the build reads)
run stage1-after 10800 env S="$S/after" FIRMIANA="$B" sh firmiana-tools/pg/stage1.sh || done_
A=$S/after/stage1
mkdir -p "$S/base/tree"
for d in targets bin elm-home-difftest; do ln -s "$W/$d" "$S/base/$d"; done
git archive "$BASE" | tar -x -C "$S/base/tree"
run stage1-base 10800 env S="$S/base/stage" FIRMIANA="$B" sh "$S/base/tree/firmiana-tools/pg/stage1.sh" || done_
P=$S/base/stage/stage1

say ""; say "== the C of SelfMain (native and normal WASM fmn)"
say "integ/dec39: $($CAP timeout 120 sha256sum "$P/project/firmiana-e1.c" | cut -c1-64) $(stat -c %s "$P/project/firmiana-e1.c") bytes"
say "feat/pg-small: $($CAP timeout 120 sha256sum "$A/project/firmiana-e1.c" | cut -c1-64) $(stat -c %s "$A/project/firmiana-e1.c") bytes"
# INTEG-40: a variable NAME_LINE_COLUMN carries the line of its definition (v_calls_1070_75), which lines added above it move;
# both sides are compared with that number replaced, and every other difference fails
nolines() { sed -E 's/\b(v_[A-Za-z0-9_]*[A-Za-z0-9])_[0-9]+_([0-9]+)(__[0-9]+)?\b/\1_L_\2\3/g' "$1" > "$2"; }
if $CAP timeout 300 cmp -s "$P/project/firmiana-e1.c" "$A/project/firmiana-e1.c"; then say "byte-identical"
elif nolines "$P/project/firmiana-e1.c" "$S/base.nolines.c" && nolines "$A/project/firmiana-e1.c" "$S/after.nolines.c" \
     && $CAP timeout 300 cmp -s "$S/base.nolines.c" "$S/after.nolines.c"; then say "identical but for line numbers in variable names"
else
  failed=1; say "DIFFERENT (logs/cdiff.txt)"
  $CAP timeout 600 diff "$S/base.nolines.c" "$S/after.nolines.c" | head -200 > "$LOGS/cdiff.txt"
fi
rm -f "$S/base.nolines.c" "$S/after.nolines.c"

# the page's module: before, after, after without Known
run wasm-before 10800 env STAGE1="$P" OUT="$S/wasm-before" STACK=4194304 sh "$S/base/tree/firmiana-tools/pg/build_wasm.sh" || done_
run wasm-after 10800 env STAGE1="$A" OUT="$S/wasm-after" STACK=4194304 sh firmiana-tools/pg/build_wasm.sh || done_
run wasm-noknown 10800 env FIRMIANA_NO_KNOWN=1 STAGE1="$A" OUT="$S/wasm-noknown" STACK=4194304 sh firmiana-tools/pg/build_wasm.sh
say ""; say "== the page's module (bytes; .br is brotli -q 11)"
for v in before after noknown; do
  mkdir -p "$RES/wasm/$v"
  cp "$S/wasm-$v"/sizes.txt "$S/wasm-$v"/fmn.Oz.wasm "$RES/wasm/$v/" 2>/dev/null
  say "$v: $(grep '^fmn.Oz.wasm' "$S/wasm-$v/sizes.txt" || echo 'not built')"
done
say "C: before $(stat -c %s "$P/project/firmiana-e1.c"), after $(stat -c %s "$S/wasm-after/firmiana-page.c"), noknown $(stat -c %s "$S/wasm-noknown/firmiana-page.c" 2>/dev/null)"
say "lines naming CGen in the C: before $(grep -c CGen "$P/project/firmiana-e1.c"), after $(grep -c CGen "$S/wasm-after/firmiana-page.c")"
WASM=$S/wasm-after/fmn.Oz.wasm
[ -f "$WASM" ] || { failed=1; say "FAILED: no $WASM"; done_; }

# npm ci here first, once (the tests' puppeteer, the editor's esbuild)
[ -d "$T/node_modules" ] || run npm-test 600 sh -c 'cd "$1" && npm ci --no-audit --no-fund' sh "$T"
E=$ROOT/firmiana-tools/pg/page/editor
[ -d "$E/node_modules" ] || run npm-editor 600 sh -c 'cd "$1" && npm ci --no-audit --no-fund' sh "$E"

run pg_dist 14400 env S="$S/dist" STAGE1="$A" WASM="$WASM" ELMFIC="$B" OUT="$OUT" sh firmiana-tools/pg/pg_dist.sh || done_

say ""; say "== instructions (perf, user space, node --single-threaded; median of 3)"
set -- "after=$WASM"
[ -f "$S/wasm-before/fmn.Oz.wasm" ] && set -- "before=$S/wasm-before/fmn.Oz.wasm" "$@"
[ -f "$S/wasm-noknown/fmn.Oz.wasm" ] && set -- "$@" "noknown=$S/wasm-noknown/fmn.Oz.wasm"
run count 7200 python3 firmiana-tests/pg/pgsmall_count.py --bundle "$S/dist/bundle" --work "$S/count" "$@"
tee -a "$SUM" < "$LOGS/count.txt"

say ""; say "== acceptance (after, Known on)"
run pgpkgs 7200 python3 firmiana-tests/pg/pkgs/run.py --elm "$B" --self "$A/project/firmiana-e1" --wasm "$WASM" \
  --bundle "$S/dist/bundle" --work "$S/pkgs" --report "$RES/pkgs-failures.txt"
say "$(grep '^pgpkgs:' "$LOGS/pgpkgs.txt" | tail -1)"
run pg_check 7200 python3 firmiana-tools/pg/pg_check.py --wasm "$WASM" --e1 "$A/project/firmiana-e1" --elm "$B" --work "$S/check"
say "pg_check: $(tail -1 "$LOGS/pg_check.txt" | cut -c1-300)"

mkdir -p "$S/page"
page page-run 4200 env S="$S/page" DIST="$OUT" PORT=8793 BROWSERS=$BROWSERS ELMFIC="$B" sh "$T/run.sh"
curl -s -X POST --data '[]' http://127.0.0.1:8793/result > /dev/null   # when a test died before pg_page_test.mjs stopped the server
page release 1800 node "$T/pg_release_test.mjs" --dist "$OUT" --browsers $BROWSERS
page release-bundled 1800 node "$T/pg_release_test.mjs" --dist "$OUT" --browsers $BROWSERS --bundled-decoder
page pkgs-page 1800 node "$T/pg_pkgs_test.mjs" --dist "$OUT" --browsers $BROWSERS
served 8794 "$OUT" page picker 1800 node "$T/pg_pkg_test.mjs" --url http://127.0.0.1:8794/ --browsers $BROWSERS
if run redeploy-b 1800 env ELMFIC="$B" python3 "$T/redeploy_b.py" --wasm "$WASM" --bundle "$S/dist/bundle" --out "$S/b" --work "$S/b-work"; then
  page redeploy 2400 node "$T/pg_redeploy_test.mjs" --a "$OUT" --b "$S/b" --browsers $BROWSERS
fi
$CAP timeout 120 python3 "$ROOT/firmiana-tests/pg/pg_counts.py" "$S/pages.status" "$RES" "$RES/pages.txt" "$S/dist"
tee -a "$SUM" < "$RES/pages.txt"
done_
