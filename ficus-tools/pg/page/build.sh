#!/bin/sh
# build.sh (PG-2): the playground as one static folder, OUT (default page/dist), that a website can copy as it is.
#   WASM=.../ficus.Oz.wasm BUNDLE=.../bundle [OUT=DIR] [ELMFIC=compiler] sh ficus-tools/pg/page/build.sh
# WASM and BUNDLE (home-prebuilt.tar, app.tar) are what ficus-tools/pg/build.sh writes to $S/pg (STACK 4 MB: PG-2 note).
# The page (src/*.elm) is compiled by ELMFIC (default the workspace's bin/elmficHead) with --optimize, then minified with
# esbuild when there is one. The editor is the committed vendor/codemirror.js (editor/build_editor.sh). Writes OUT/manifest.json
# (what the worker loads) and OUT/sizes.txt (raw, gzip -9, brotli -q 11 of every file). Serve: python3 ../web/pg_serve.py OUT.
set -e
PAGE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$PAGE/../../.." && pwd)
WASM=${WASM:?}; BUNDLE=${BUNDLE:?}
OUT=${OUT:-$PAGE/dist}
ELMFIC=${ELMFIC:-$ROOT/../bin/elmficHead}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
rm -rf "$OUT"; mkdir -p "$OUT/js" "$OUT/vendor" "$OUT/bundle" "$OUT/examples"
(cd "$PAGE" && $CAP timeout 600 "$ELMFIC" make src/Main.elm --optimize --output="$OUT/page.raw.js" > "$OUT/elm.log" 2>&1) || { cat "$OUT/elm.log"; exit 1; }
ESB=$PAGE/editor/node_modules/.bin/esbuild; [ -x "$ESB" ] || ESB=$(command -v esbuild || true)
if [ -n "$ESB" ]; then $CAP timeout 300 "$ESB" "$OUT/page.raw.js" --minify --target=es2020 --log-level=warning --outfile="$OUT/page.js"
else cp "$OUT/page.raw.js" "$OUT/page.js"; fi
rm -f "$OUT/page.raw.js" "$OUT/elm.log"
cp "$PAGE/index.html" "$PAGE/style.css" "$OUT/"
cp "$PAGE"/js/*.mjs "$PAGE/../web/pg_wasi.mjs" "$OUT/js/"
cp "$PAGE"/vendor/* "$OUT/vendor/"
cp "$PAGE"/examples/* "$OUT/examples/"
cp "$WASM" "$OUT/ficus.wasm"
cp "$BUNDLE/home-prebuilt.tar" "$BUNDLE/app.tar" "$OUT/bundle/"
COMMIT=$(git -C "$ROOT" rev-parse --short=8 HEAD 2>/dev/null || echo unknown)
cat > "$OUT/manifest.json" <<JSON
{"wasm": "ficus.wasm", "wasmBytes": $(stat -c %s "$OUT/ficus.wasm"), "wasmSha256": "$(sha256sum "$OUT/ficus.wasm" | cut -c1-16)",
 "home": "bundle/home-prebuilt.tar", "project": "bundle/app.tar", "commit": "$COMMIT", "built": "$(date -u +%Y-%m-%dT%H:%MZ)"}
JSON
cd "$OUT"
find . -type f ! -name sizes.txt | sort | while read -r f; do
  printf "%-32s raw %9d gzip9 %9d brotli11 %9d\n" "$f" "$(stat -c %s "$f")" "$(gzip -9c "$f" | wc -c)" "$(brotli -q 11 -c "$f" | wc -c)"
done > sizes.txt
awk '{r+=$3; g+=$5; b+=$7} END {printf "%-32s raw %9d gzip9 %9d brotli11 %9d\n", "total", r, g, b}' sizes.txt >> sizes.txt
cat sizes.txt
