#!/bin/sh
# build_local.sh (PG-3): the page of `fmn playground`, committed in firmiana-tools/pg/local and embedded in both compilers
# (terminal/src/Playground/Assets.hs by Template Haskell; firmiana-tools/t5/assets.py as C arrays). The page of PG-2 and PG-2b
# without the WASM compiler, its bundle and the worker: the server is the compiler. Run it after a change of page/; then
# rebuild the compilers.
#   [ELMFIC=compiler] sh firmiana-tools/pg/page/build_local.sh
set -e
PAGE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$PAGE/../../.." && pwd)
OUT=$PAGE/../local
ELMFIC=${ELMFIC:-$ROOT/../bin/elmficHead}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/pglocal.XXXXXX")
(cd "$PAGE" && $CAP timeout 600 "$ELMFIC" make src/Main.elm --optimize --output="$TMP/page.raw.js" > "$TMP/elm.log" 2>&1) || { cat "$TMP/elm.log"; exit 1; }
ESB=$PAGE/editor/node_modules/.bin/esbuild; [ -x "$ESB" ] || ESB=$(command -v esbuild || true)
[ -n "$ESB" ] || { echo "build_local.sh: needs esbuild (page/editor: npm ci)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT/js" "$OUT/vendor" "$OUT/examples"
$CAP timeout 300 "$ESB" "$TMP/page.raw.js" --minify --target=es2020 --log-level=warning --outfile="$OUT/page.js"
cp "$PAGE/index.html" "$PAGE/style.css" "$PAGE"/firmiana-icon-*.png "$OUT/"
for f in glue backend run share store files zip disk guard; do cp "$PAGE/js/$f.mjs" "$OUT/js/"; done
cp "$PAGE/vendor/codemirror.js" "$OUT/vendor/"
cp "$PAGE"/examples/index.json "$PAGE"/examples/counter.elm "$PAGE"/examples/vector.fmn "$PAGE"/examples/type-error.elm "$OUT/examples/"
rm -rf "$TMP"
( cd "$OUT" && find . -type f | sort | xargs wc -c )
