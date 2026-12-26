#!/bin/sh
# run_local.sh (PG-3): the page under `fmn playground`: PG-2's pg_page_test.mjs with --local against one server, then
# pg_local_test.mjs (saving to the folder, outside changes; it starts its own servers). npm ci here first, once.
#   S=SCRATCH FIRMIANA=compiler [BROWSERS=chrome,firefox] [HOME_PKGS=package home] sh firmiana-tools/pg/page/test/run_local.sh
# FIRMIANA_HOME is a fresh copy of HOME_PKGS (default the workspace's elm-home-difftest/0.19.3); no network.
set -e
T=$(cd "$(dirname "$0")" && pwd)
W=$(cd "$T/../../../../.." && pwd)
S=${S:?}; FIRMIANA=${FIRMIANA:?}; BROWSERS=${BROWSERS:-chrome,firefox}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
R=$S/pglocal; rm -rf "$R"; mkdir -p "$R"
cp -r "${HOME_PKGS:-$W/elm-home-difftest/0.19.3}" "$R/home"
export FIRMIANA_HOME=$R/home https_proxy=http://127.0.0.1:9 http_proxy=http://127.0.0.1:9 TMPDIR=$R
unset ELM_HOME
[ -d "$T/node_modules" ] || (cd "$T" && $CAP timeout 300 npm ci --no-audit --no-fund)
$CAP timeout 1800 "$FIRMIANA" playground "$R/page" --no-browser > "$R/server.txt" 2>&1 &
SERVER=$!
i=0; until grep -q "http://127" "$R/server.txt" 2>/dev/null || [ $i -gt 120 ]; do sleep 0.5; i=$((i+1)); done
URL=$(grep -o "http://127[^ ]*" "$R/server.txt" | head -1)
rc=0
$CAP timeout 1200 node "$T/pg_page_test.mjs" --url "$URL" --local --shots "$R/shots" --browsers "$BROWSERS" || rc=1
# PG-4: themes and the two-tab guard, on a folder of its own
kill $SERVER 2>/dev/null || true
$CAP timeout 1800 "$FIRMIANA" playground "$R/theme" --no-browser > "$R/server2.txt" 2>&1 &
SERVER=$!
i=0; until grep -q "http://127" "$R/server2.txt" 2>/dev/null || [ $i -gt 120 ]; do sleep 0.5; i=$((i+1)); done
$CAP timeout 1200 node "$T/pg_theme_test.mjs" --url "$(grep -o "http://127[^ ]*" "$R/server2.txt" | head -1)" --local --folder "$R/theme" \
  --shots "$R/theme-shots" --browsers "$BROWSERS" || rc=1
kill $SERVER 2>/dev/null || true
$CAP timeout 1200 node "$T/pg_local_test.mjs" --firmiana "$FIRMIANA" --work "$R" --shots "$R/shots" --browsers "$BROWSERS" || rc=1
exit $rc
