#!/bin/sh
# postrename_dist.sh (TOOL-POSTRENAME): the trial online dist/ of this commit and every online suite, as one night queue step
# (run:firmiana-tests/pg/postrename_dist.sh), or by hand:  [S=/scratch] sh firmiana-tests/pg/postrename_dist.sh
# It takes the gate lock itself (exclusive; already held under nq/run.sh). From a clean worktree:
#   the Haskell compiler (cabal), kept as <workspace>/bin/elmficPOSTDIST and recorded in bin/BUILDS.txt;
#   pg_dist.sh into <workspace>/results/postrename/dist (with it the 122 package bundles);
#   run.sh (history, store, theme, page), release (also --bundled-decoder), package bundles, picker, redeploy: Chrome, Firefox, WebKit;
#   pg/pkgs/run.py for 10 packages;
#   dist/ into <workspace>/results/saf2/dist, and the Safari kit's steps in WebKit against its serve.rb.
# The counts and sizes go to <workspace>/results/postrename/summary.txt, the logs to results/postrename/logs. Exit 1 on a failure.
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
[ -n "$POSTRENAME_LOCKED" ] || exec env POSTRENAME_LOCKED=1 bash "$ROOT/firmiana-tests/gatelock.sh" run -x pgdist sh "$ROOT/firmiana-tests/pg/postrename_dist.sh"
W=$(dirname "$ROOT")
S=${S:-${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/postrename-dist}
RES=$W/results/postrename
OUT=$RES/dist
LOGS=$RES/logs
KIT=$W/results/saf2
T=$ROOT/firmiana-tools/pg/page/test
BROWSERS=chrome,firefox,webkit
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
export WASI_SDK_PATH=${WASI_SDK_PATH:-/opt/wasi-sdk}
rm -rf "$S" "$LOGS" "$RES/summary.txt"
mkdir -p "$S/tmp" "$LOGS"
: > "$S/status"
export TMPDIR=$S/tmp
cd "$ROOT" || exit 2

finish() {
  $CAP timeout 120 python3 "$ROOT/firmiana-tests/pg/pg_counts.py" "$S/status" "$RES" "$RES/summary.txt" "$S/dist"
  cat "$RES/summary.txt"
}
# suite NAME TIMEOUT CMD...: CMD capped, its output in LOGS/NAME.txt, its exit status in the summary
suite() {
  n=$1; t=$2; shift 2
  echo "postrename_dist: $n ($(date +%T))"
  $CAP timeout "$t" "$@" > "$LOGS/$n.txt" 2>&1; rc=$?
  echo "$n $rc $LOGS/$n.txt" >> "$S/status"
  [ $rc -eq 0 ] || failed=1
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
failed=0

build() {
  sh firmiana-tests/stamp.sh && cabal -j1 build exe:fmn --ghc-options="+RTS -M6g -RTS" && cp "$(cabal list-bin exe:fmn)" "$W/bin/elmficPOSTDIST"
}
echo "postrename_dist: compiler ($(date +%T))"
build > "$LOGS/build.txt" 2>&1; rc=$?
echo "build $rc $LOGS/build.txt" >> "$S/status"
[ $rc -eq 0 ] || { finish; exit 1; }
B=$W/bin/elmficPOSTDIST
HEAD9=$(git rev-parse --short=9 HEAD)
echo "elmficPOSTDIST: $(git symbolic-ref --short -q HEAD || echo detached) $HEAD9, built by firmiana-tests/pg/postrename_dist.sh; GHC -j1 -M6g; $(date +%F); sha256 $(sha256sum "$B" | cut -c1-16)" >> "$W/bin/BUILDS.txt"

[ -d "$T/node_modules" ] || (cd "$T" && $CAP timeout 600 npm ci --no-audit --no-fund) > "$LOGS/npm-test.txt" 2>&1
E=$ROOT/firmiana-tools/pg/page/editor
[ -d "$E/node_modules" ] || (cd "$E" && $CAP timeout 600 npm ci --no-audit --no-fund) > "$LOGS/npm-editor.txt" 2>&1

suite pg_dist 14400 env S="$S/dist" FIRMIANA="$B" ELMFIC="$B" OUT="$OUT" sh firmiana-tools/pg/pg_dist.sh || { finish; exit 1; }
WASM=$S/dist/wasm/fmn.Oz.wasm; [ -f "$WASM" ] || WASM=$S/dist/wasm/fmn.wasm

mkdir -p "$S/page"
suite page-run 4200 env S="$S/page" DIST="$OUT" PORT=8793 BROWSERS=$BROWSERS ELMFIC="$B" sh "$T/run.sh"
curl -s -X POST --data '[]' http://127.0.0.1:8793/result > /dev/null   # when a test died before pg_page_test.mjs stopped the server
suite release 1800 node "$T/pg_release_test.mjs" --dist "$OUT" --browsers $BROWSERS
suite release-bundled 1800 node "$T/pg_release_test.mjs" --dist "$OUT" --browsers $BROWSERS --bundled-decoder
suite pkgs-page 1800 node "$T/pg_pkgs_test.mjs" --dist "$OUT" --browsers $BROWSERS
served 8794 "$OUT" suite picker 1800 node "$T/pg_pkg_test.mjs" --url http://127.0.0.1:8794/ --browsers $BROWSERS
if suite redeploy-b 1800 env ELMFIC="$B" python3 "$T/redeploy_b.py" --wasm "$WASM" --bundle "$S/dist/bundle" --out "$S/b" --work "$S/b-work"; then
  suite redeploy 2400 node "$T/pg_redeploy_test.mjs" --a "$OUT" --b "$S/b" --browsers $BROWSERS
fi
suite pkgs-10 3600 python3 firmiana-tests/pg/pkgs/run.py --elm "$B" --self "$S/dist/stage1/project/firmiana-e1" --wasm "$WASM" \
  --bundle "$S/dist/bundle" --work "$S/pkgs" --report "$RES/pkgs-failures.txt" \
  --only ianmackenzie/elm-geometry,elm/http,elm/json,elm/parser,elm/bytes,elm-community/list-extra,mdgriffith/elm-ui,rtfeldman/elm-css,dillonkearns/elm-markdown,elm-explorations/linear-algebra

rm -rf "$KIT/dist"; cp -r "$OUT" "$KIT/dist"
$CAP timeout 1200 ruby "$KIT/serve/serve.rb" "$KIT/dist" 8125 > "$LOGS/serve-kit.txt" 2>&1 &
kit=$!
sleep 1
suite safari-kit 900 node firmiana-tests/pg/saf_serve_test.mjs --kit "$KIT" --url http://127.0.0.1:8125/ --log "$LOGS/serve-kit.txt"
kill $kit 2>/dev/null; wait $kit 2>/dev/null

finish
exit $failed
