#!/bin/bash
# DIST-1: builds ficus-<version>-linux-x86_64.tar.gz (bin/ficus, docs/guide, LICENSE, README-TESTERS.md).
# usage: scripts/dist.sh [OUT_DIR]      (default: ./dist-out)
# FICUS_BIN=path uses that binary instead of building one; the commit and date in `ficus version` are those the binary was built with
# (touch compiler/src/Ficus/BuildInfo.hs before building to refresh them).
set -eu
R=$(cd "$(dirname "$0")/.." && pwd); cd "$R"
OUT=$(realpath -m "${1:-$R/dist-out}")
VERSION=$(sed -n 's/^ficusVersion = "\(.*\)"$/\1/p' compiler/src/Ficus/Dist.hs)
[ -n "$VERSION" ] || { echo "dist.sh: cannot read the version from compiler/src/Ficus/Dist.hs" >&2; exit 1; }
if [ -n "${FICUS_BIN:-}" ]; then BIN=$FICUS_BIN; else
  # the commit and date are compiled in (Ficus.BuildInfo): change that file for the build so they are taken again, restore it after
  echo "-- stamp $(date +%s)" >> compiler/src/Ficus/BuildInfo.hs; trap 'git checkout -q -- compiler/src/Ficus/BuildInfo.hs' EXIT
  cabal -j1 build exe:ficus --ghc-options="+RTS -M6g -RTS" >&2
  BIN=$(cabal list-bin exe:ficus)
fi
[ -x "$BIN" ] || { echo "dist.sh: no binary at $BIN" >&2; exit 1; }
NAME=ficus-$VERSION-linux-x86_64
STAGE=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/dist.XXXXXX"); trap 'rm -rf "$STAGE"; git checkout -q -- compiler/src/Ficus/BuildInfo.hs' EXIT
mkdir -p "$STAGE/$NAME/bin" "$STAGE/$NAME/docs"
install -m755 "$BIN" "$STAGE/$NAME/bin/ficus"
strip "$STAGE/$NAME/bin/ficus" 2>/dev/null || true
# the guide chapters that ship (00-compatibility.md is a stale draft); the test markers of the examples are left out
mkdir "$STAGE/$NAME/docs/guide"
for f in docs/guide/0[1-6]-*.md; do sed '/^<!-- guide/d' "$f" > "$STAGE/$NAME/docs/guide/$(basename "$f")"; done
cp LICENSE "$STAGE/$NAME/LICENSE"
sed "s/@VERSION@/$VERSION/g" scripts/README-TESTERS.md > "$STAGE/$NAME/README-TESTERS.md"
mkdir -p "$OUT"
tar --owner=0 --group=0 --numeric-owner --sort=name -C "$STAGE" -czf "$OUT/$NAME.tar.gz" "$NAME"
echo "$OUT/$NAME.tar.gz"
