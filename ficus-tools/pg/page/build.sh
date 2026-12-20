#!/bin/sh
# build.sh (PG-2, PG-2b): the playground as one static folder, OUT (default page/dist), that a website can copy as it is.
#   WASM=.../ficus.Oz.wasm BUNDLE=.../bundle [OUT=DIR] [ELMFIC=compiler] sh ficus-tools/pg/page/build.sh
# WASM is what ficus-tools/pg/build.sh writes to $S/pg; BUNDLE is pg_pkgs.py's output (PG-5b: home-prebuilt.tar, app.tar and the
# package bundles pkg/, made by that same WASM) or build.sh's bundle/ (no packages beyond the start project); STACK (default 4 MB) is the
# WASM build's linker stack size (PG-2 note: a program that imports Vector needs 2.05 MB).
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
cp "$PAGE/index.html" "$PAGE/style.css" "$PAGE/packages.json" "$OUT/"
cp "$PAGE"/js/*.mjs "$PAGE/../web/pg_wasi.mjs" "$OUT/js/"
cp "$PAGE"/vendor/* "$OUT/vendor/"
cp "$PAGE"/examples/* "$OUT/examples/"
cp "$WASM" "$OUT/ficus.wasm"
cp "$BUNDLE/home-prebuilt.tar" "$OUT/bundle/"
# PG-5b: one bundle per package, fetched when a project needs it (js/pkgstore.mjs)
PACKAGES=
if [ -f "$BUNDLE/pkg/index.json" ]; then
  cp -r "$BUNDLE/pkg" "$OUT/bundle/"
  PACKAGES=" \"packages\": \"bundle/pkg/index.json?h=$(sha256sum "$BUNDLE/pkg/index.json" | cut -c1-16)\",
 \"base\": $(python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["base"]))' "$BUNDLE/pkg/index.json"),"
fi
# the elm.json of the playground's project, the one a downloaded .zip carries (PG-2b)
tar -xOf "$BUNDLE/app.tar" elm.json > "$OUT/bundle/elm.json"
# the project with the overlays compiled (prebuild_project.mjs: Chrome's Worker cannot type-check Vector's overlay); node needs
# a big stack for that one compile
$CAP timeout 600 sh -c "ulimit -s 65536 && node --stack-size=60000 '$PAGE/prebuild_project.mjs' --wasm '$WASM' --stack ${STACK:-4194304} \
  --home '$BUNDLE/home-prebuilt.tar' --app '$BUNDLE/app.tar' --out '$OUT/bundle/project.tar'"
COMMIT=$(git -C "$ROOT" rev-parse --short=8 HEAD 2>/dev/null || echo unknown)
cat > "$OUT/manifest.json" <<JSON
{"wasm": "ficus.wasm", "wasmBytes": $(stat -c %s "$OUT/ficus.wasm"), "wasmSha256": "$(sha256sum "$OUT/ficus.wasm" | cut -c1-16)",
 "home": "bundle/home-prebuilt.tar", "project": "bundle/project.tar",$PACKAGES "commit": "$COMMIT", "built": "$(date -u +%Y-%m-%dT%H:%MZ)"}
JSON
cd "$OUT"
find . -type f ! -name sizes.txt | sort | while read -r f; do
  printf "%-32s raw %9d gzip9 %9d brotli11 %9d\n" "$f" "$(stat -c %s "$f")" "$(gzip -9c "$f" | wc -c)" "$(brotli -q 11 -c "$f" | wc -c)"
done > sizes.txt
awk '{r+=$3; g+=$5; b+=$7} END {printf "%-32s raw %9d gzip9 %9d brotli11 %9d\n", "total", r, g, b}' sizes.txt >> sizes.txt
cat sizes.txt
