#!/bin/sh
# pg_dist.sh (PG-6): the online playground as one pinned folder that a static host serves as it is (docs/notes/PG-6.md).
#   S=/scratch FIRMIANA=/abs/compiler-of-this-commit [OUT=DIR] [SMALL=0] [STAGE1=dir] [WASM=fmn.Oz.wasm] sh firmiana-tools/pg/pg_dist.sh
# From a clean worktree: stage 1 (stage1.sh, unless STAGE1), the WASM compiler (build_wasm.sh, unless WASM; -Oz, SMALL=0: -O2), the
# package bundles (pg_pkgs.py), the page (page/build.sh) into OUT (default <workspace>/results/pg6b/dist, not committed), and
# OUT/dist-manifest.json: each file's size and SHA-256, the commit, the compiler's version, the tools and this command.
# PG-6b: the files have content-hashed names (pg_hash.py). Hosting: index.html and entry.js with Cache-Control: no-cache; every
# other file may be max-age=31536000, immutable. PG-7: keeping the earlier build's files lets open pages go on fully.
# Heavy steps run under systemd-run inside those scripts; run it so that nothing else heavy runs beside it.
set -e
P=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$P/../.." && pwd)
S=${S:?set S to a scratch directory}
OUT=${OUT:-$(dirname "$ROOT")/results/pg6b/dist}
ELMFIC=${ELMFIC:-$ROOT/../bin/elmficHead}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 --"
export ELMFIC
CHANGED=$(git -C "$ROOT" status --porcelain --untracked-files=no -- . ':!compiler/src/Firmiana/BuildInfo.hs')
[ -z "$CHANGED" ] || { echo "pg_dist.sh: the worktree has uncommitted changes; a pinned dist is made from a commit"; exit 1; }
CMD="S=$S${FIRMIANA:+ FIRMIANA=$FIRMIANA}${STAGE1:+ STAGE1=$STAGE1}${WASM:+ WASM=$WASM}${SMALL:+ SMALL=$SMALL} OUT=$OUT sh firmiana-tools/pg/pg_dist.sh"
mkdir -p "$S"
if [ -z "$STAGE1" ]; then
  FIRMIANA=${FIRMIANA:?set FIRMIANA (the Haskell compiler of this commit) or STAGE1} S=$S sh "$P/stage1.sh"
  STAGE1=$S/stage1
fi
if [ -z "$WASM" ]; then
  STAGE1=$STAGE1 OUT=$S/wasm STACK=4194304 SMALL=$SMALL sh "$P/build_wasm.sh"
  WASM=$S/wasm/fmn.Oz.wasm; [ -f "$WASM" ] || WASM=$S/wasm/fmn.wasm
fi
COMPILER=$($CAP timeout 60 "$STAGE1/project/firmiana-e1" version | head -1)
rm -rf "$S/bundle" "$S/pkgs-work"
$CAP timeout 3600 python3 "$P/pg_pkgs.py" --wasm "$WASM" --work "$S/pkgs-work" --out "$S/bundle"
rm -rf "$OUT"; mkdir -p "$(dirname "$OUT")"
WASM=$WASM BUNDLE=$S/bundle OUT=$OUT sh "$P/page/build.sh" > "$S/page.log"
mv "$OUT/sizes.txt" "$(dirname "$OUT")/sizes.txt"
ESB=$P/page/editor/node_modules/.bin/esbuild; [ -x "$ESB" ] || ESB=$(command -v esbuild || true)
SDK=${WASI_SDK_PATH:-/opt/wasi-sdk}
WO=${WASM_OPT:-$HOME/emsdk-main/upstream/bin/wasm-opt}
$CAP timeout 600 python3 - "$OUT" "$(git -C "$ROOT" rev-parse HEAD)" "$COMPILER" "$CMD" \
  "page compiler: $("$ELMFIC" --version 2>&1 | head -1)" \
  "clang: $("$SDK/bin/clang" --version | head -1)" \
  "wasm-opt: $([ -x "$WO" ] && "$WO" --version || echo none)" \
  "esbuild: $([ -n "$ESB" ] && "$ESB" --version || echo none)" \
  "$(brotli --version)" <<'EOF'
import hashlib, json, os, sys
out, commit, compiler, command, tools = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:]
files = {}
for d, dirs, names in os.walk(out):
    for n in names:
        p = os.path.join(d, n)
        data = open(p, "rb").read()
        files[os.path.relpath(p, out)] = {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
total = sum(f["bytes"] for f in files.values())
with open(os.path.join(out, "dist-manifest.json"), "w") as f:
    json.dump({"commit": commit, "compiler": compiler, "command": command, "tools": tools, "totalBytes": total,
               "files": files}, f, indent=1, sort_keys=True)
    f.write("\n")
print("pg_dist: %s: %d files, %d bytes (and dist-manifest.json)" % (out, len(files), total))
EOF
