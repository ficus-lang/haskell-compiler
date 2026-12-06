#!/bin/bash
# DIST-1: builds ficus-<version>-linux-x86_64.tar.gz (bin/ficus, docs/guide, LICENSE, README-TESTERS.md).
# usage: scripts/dist.sh [OUT_DIR]      (default: ./dist-out)
# FICUS_BIN=path uses that binary instead of building one; the commit and date in `ficus --version` are those the binary was built with
# (touch compiler/src/Ficus/BuildInfo.hs before building to refresh them).
set -eu
R=$(cd "$(dirname "$0")/.." && pwd); cd "$R"
OUT=$(realpath -m "${1:-$R/dist-out}")
VERSION=$(sed -n 's/^ficusVersion = "\(.*\)"$/\1/p' compiler/src/Ficus/Dist.hs)
[ -n "$VERSION" ] || { echo "dist.sh: cannot read the version from compiler/src/Ficus/Dist.hs" >&2; exit 1; }
if [ -n "${FICUS_BIN:-}" ]; then BIN=$FICUS_BIN; else
  # the commit and date are compiled in: drop the objects of Ficus.BuildInfo so they are taken again
  find dist-newstyle -path "*Ficus/BuildInfo.*" -type f -delete 2>/dev/null || true
  cabal -j1 build exe:ficus --ghc-options="+RTS -M6g -RTS" >&2
  BIN=$(cabal list-bin exe:ficus)
fi
[ -x "$BIN" ] || { echo "dist.sh: no binary at $BIN" >&2; exit 1; }
NAME=ficus-$VERSION-linux-x86_64
STAGE=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/dist.XXXXXX"); trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/$NAME/bin" "$STAGE/$NAME/docs"
install -m755 "$BIN" "$STAGE/$NAME/bin/ficus"
strip "$STAGE/$NAME/bin/ficus" 2>/dev/null || true
cp -r docs/guide "$STAGE/$NAME/docs/guide"
cp LICENSE "$STAGE/$NAME/LICENSE"
sed "s/@VERSION@/$VERSION/g" scripts/README-TESTERS.md > "$STAGE/$NAME/README-TESTERS.md"
mkdir -p "$OUT"
tar --owner=0 --group=0 --numeric-owner --sort=name -C "$STAGE" -czf "$OUT/$NAME.tar.gz" "$NAME"
echo "$OUT/$NAME.tar.gz"
