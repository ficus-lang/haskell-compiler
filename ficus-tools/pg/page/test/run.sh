#!/bin/sh
# run.sh (PG-2): serves DIST with ../../web/pg_serve.py and runs pg_page_test.mjs on it (npm ci here first, once).
#   S=SCRATCH [DIST=../dist] [PORT=8765] [BROWSERS=chrome,firefox] sh ficus-tools/pg/page/test/run.sh
# Writes $S/pgtest/result.json (the summary) and $S/pgtest/shots/*.png.
set -e
T=$(cd "$(dirname "$0")" && pwd)
S=${S:?}; DIST=${DIST:-$T/../dist}; PORT=${PORT:-8765}; BROWSERS=${BROWSERS:-chrome,firefox}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
mkdir -p "$S/pgtest"
[ -d "$T/node_modules" ] || (cd "$T" && $CAP timeout 300 npm ci --no-audit --no-fund)
$CAP timeout 1200 python3 "$T/../../web/pg_serve.py" "$DIST" "$S/pgtest/result.json" "$PORT" &
sleep 1
TMPDIR=$S/pgtest $CAP timeout 1200 node "$T/pg_page_test.mjs" --url "http://127.0.0.1:$PORT/" --shots "$S/pgtest/shots" --browsers "$BROWSERS"
