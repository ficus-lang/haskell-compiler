#!/bin/sh
# pgpkgs.sh (PG-5b): the night job `pgpkgs` (nq step run:ficus-tests/pg/pkgs/pgpkgs.sh; not a gates.sh step): the package
# bundles made by the WASM compiler, then run.py over all 122 curated packages. The binaries are the ones PG-5b recorded in
# bin/BUILDS.txt: bin/elmficPG5B (Haskell), bin/elmficPG5B-self (self-hosted), bin/elmficPG5B.wasm (the page's) and
# bin/elmficPG5B-pkg.wasm (the same with a deep stack: builds the bundles). The failures go to results/pg5b/pgpkgs.txt.
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
W=$(dirname "$ROOT")
B=${PG_BIN:-$W/bin/elmficPG5B}
S=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/pgpkgs.XXXXXX") || exit 1
trap 'rm -rf "$S"' EXIT
for f in "$B" "$B-self" "$B.wasm" "$B-pkg.wasm"; do [ -f "$f" ] || { echo "pgpkgs: no $f"; exit 1; }; done
rc=0
python3 "$ROOT/ficus-tools/pg/pg_pkgs.py" --wasm "$B-pkg.wasm" --work "$S/build" --out "$S/bundle" || rc=1
[ -f "$S/bundle/pkg/index.json" ] || exit 1
python3 "$ROOT/ficus-tests/pg/pkgs/run.py" --elm "$B" --self "$B-self" --wasm "$B.wasm" --bundle "$S/bundle" --work "$S/run" \
  --report "$W/results/pg5b/pgpkgs.txt" > "$S/run.log" 2>&1 || rc=1
grep -v "^ok " "$S/run.log" | tail -20
exit $rc
