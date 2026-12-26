#!/bin/sh
# build_editor.sh (PG-2): bundles CodeMirror 6 (the exact versions of package.json and package-lock.json) with entry.js into
# ../vendor/codemirror.js, one minified ES2020 script that defines <fmn-editor>; writes ../vendor/VERSIONS.txt and
# ../vendor/LICENSE-codemirror.txt (MIT). Run once when the versions change; the output is committed, so the page needs no
# network and no npm. Needs node and npm (npm ci fetches the packages into editor/node_modules, which git ignores).
set -e
cd "$(dirname "$0")"
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
$CAP timeout 600 npm ci --no-audit --no-fund
mkdir -p ../vendor
$CAP timeout 300 ./node_modules/.bin/esbuild entry.js --bundle --minify --format=iife --target=es2020 --legal-comments=none \
  --outfile=../vendor/codemirror.js
{
  echo "vendor/codemirror.js: CodeMirror 6 bundled by editor/build_editor.sh with esbuild $(./node_modules/.bin/esbuild --version)"
  echo "The light and dark colours (editor/themes.js) are Firmiana's own, not a vendored theme."
  echo "All packages MIT licensed (see LICENSE-codemirror.txt). Exact versions:"
  node -e 'const l=require("./package-lock.json").packages;for(const[k,v]of Object.entries(l))if(k&&!k.includes("esbuild"))console.log("  "+k.replace("node_modules/","")+" "+v.version+" "+require("./"+k+"/package.json").license)'
} > ../vendor/VERSIONS.txt
{
  echo "CodeMirror 6 (codemirror.net), the packages listed in VERSIONS.txt; the same MIT licence text for each, as shipped in"
  echo "@codemirror/view (copied below); the @lezer packages, style-mod, crelt, w3c-keyname and @marijn/find-cluster-break are"
  echo "MIT licensed by the same author (Marijn Haverbeke) with the same text."
  echo
  cat node_modules/@codemirror/view/LICENSE
} > ../vendor/LICENSE-codemirror.txt
echo "build_editor.sh: $(wc -c < ../vendor/codemirror.js) bytes, gzip $(gzip -9c ../vendor/codemirror.js | wc -c)"
