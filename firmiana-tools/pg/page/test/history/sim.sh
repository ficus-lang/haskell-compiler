#!/bin/sh
# sim.sh (PG-2b): History.elm over long sessions: S=SCRATCH [ELMFIC=bin/elmficHead] sh firmiana-tools/pg/page/test/history/sim.sh
set -e
H=$(cd "$(dirname "$0")" && pwd); S=${S:?}
ELMFIC=${ELMFIC:-$(cd "$H/../../../../../.." && pwd)/bin/elmficHead}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
(cd "$H" && $CAP timeout 300 "$ELMFIC" make HistorySim.elm --optimize --output="$S/hist.js" > "$S/hist.log" 2>&1) || { cat "$S/hist.log"; exit 1; }
$CAP timeout 120 node "$H/sim.mjs" "$S/hist.js"
