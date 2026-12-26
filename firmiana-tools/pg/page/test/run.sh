#!/bin/sh
# run.sh (PG-2, PG-2b): serves DIST with ../../web/pg_serve.py and runs history/sim.sh (History.elm over long sessions),
# pg_store_test.mjs (saving work: PG-2b), then pg_page_test.mjs (the page: PG-2; it stops the server). npm ci here first, once.
#   S=SCRATCH [DIST=../dist] [PORT=8765] [BROWSERS=chrome,firefox(,webkit: PG-7)] [ELMFIC=bin/elmficHead] [ONLY=store|theme|page] sh firmiana-tools/pg/page/test/run.sh
# Writes $S/pgtest/result.json, $S/pgtest/store/store-result.json (the summaries) and screenshots.
set -e
T=$(cd "$(dirname "$0")" && pwd)
S=${S:?}; DIST=${DIST:-$T/../dist}; PORT=${PORT:-8765}; BROWSERS=${BROWSERS:-chrome,firefox}
ELMFIC=${ELMFIC:-$(cd "$T/../../../../.." && pwd)/bin/elmficHead}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
mkdir -p "$S/pgtest/store"
[ -d "$T/node_modules" ] || (cd "$T" && $CAP timeout 300 npm ci --no-audit --no-fund)
$CAP timeout 1800 python3 "$T/../../web/pg_serve.py" "$DIST" "$S/pgtest/result.json" "$PORT" &
sleep 1
rc=0
[ -n "$ONLY" ] || S=$S/pgtest ELMFIC=$ELMFIC sh "$T/history/sim.sh" || rc=1
if [ "${ONLY:-store}" = store ]; then
  TMPDIR=$S/pgtest $CAP timeout 1200 node "$T/pg_store_test.mjs" --url "http://127.0.0.1:$PORT/" --work "$S/pgtest/store" --elmfic "$ELMFIC" --browsers "$BROWSERS" || rc=1
fi
if [ "${ONLY:-theme}" = theme ]; then   # PG-4: the theme setting and the two-tab guard
  node "$T/contrast.mjs" || rc=1
  TMPDIR=$S/pgtest $CAP timeout 1200 node "$T/pg_theme_test.mjs" --url "http://127.0.0.1:$PORT/" --shots "$S/pgtest/theme" --browsers "$BROWSERS" || rc=1
fi
if [ "${ONLY:-page}" = page ]; then
  TMPDIR=$S/pgtest $CAP timeout 1200 node "$T/pg_page_test.mjs" --url "http://127.0.0.1:$PORT/" --shots "$S/pgtest/shots" --browsers "$BROWSERS" || rc=1
else
  curl -s -X POST --data '[]' "http://127.0.0.1:$PORT/result" > /dev/null || true
fi
exit $rc
