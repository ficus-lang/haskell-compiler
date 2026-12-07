#!/bin/bash
# DIST-1: builds ficus-<version>-linux-x86_64.tar.gz (bin/ficus, docs/guide, LICENSE, README-TESTERS.md).
# usage: scripts/dist.sh [--static] [OUT_DIR]      (default: ./dist-out)
# --static builds the static binary first (scripts/dist-static.sh, into OUT_DIR/static); that is what testers get.
# A static binary (also one named by FICUS_BIN) is packed with THIRD-PARTY-NOTICES, and the relink kit beside it is copied to
# OUT_DIR/ficus-<version>-relink.tar.gz: keep that for as long as the offer in the notices runs, do not put it in the tarball.
# FICUS_BIN=path uses that binary instead of building one; the commit and date in `ficus version` are those the binary was built with
# (touch compiler/src/Ficus/BuildInfo.hs before building to refresh them).
set -eu
R=$(cd "$(dirname "$0")/.." && pwd); cd "$R"
STATIC=; if [ "${1:-}" = --static ]; then STATIC=1; shift; fi
OUT=$(realpath -m "${1:-$R/dist-out}")
VERSION=$(sed -n 's/^ficusVersion = "\(.*\)"$/\1/p' compiler/src/Ficus/Dist.hs)
[ -n "$VERSION" ] || { echo "dist.sh: cannot read the version from compiler/src/Ficus/Dist.hs" >&2; exit 1; }
if [ -n "$STATIC" ]; then
  [ -z "${FICUS_BIN:-}" ] || { echo "dist.sh: give --static or FICUS_BIN, not both" >&2; exit 1; }
  scripts/dist-static.sh "$OUT/static" >&2; FICUS_BIN=$OUT/static/ficus
fi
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
# the notices list what is linked into the static build (scripts/dist-static.sh); regenerate them when its libraries change
KIT=
if readelf -l "$BIN" | grep -q INTERP; then
  echo "dist.sh: note: $BIN is dynamically linked: README-TESTERS.md describes the static build, and no THIRD-PARTY-NOTICES is packed" >&2
else
  cp scripts/THIRD-PARTY-NOTICES "$STAGE/$NAME/THIRD-PARTY-NOTICES"
  KIT=$(dirname "$BIN")/ficus-relink.tar.gz
  [ -f "$KIT" ] || { echo "dist.sh: no relink kit at $KIT (needed for the GMP offer)" >&2; exit 1; }
fi
mkdir -p "$OUT"
[ -z "$KIT" ] || cp "$KIT" "$OUT/ficus-$VERSION-relink.tar.gz"
tar --owner=0 --group=0 --numeric-owner --sort=name -C "$STAGE" -czf "$OUT/$NAME.tar.gz" "$NAME"
echo "$OUT/$NAME.tar.gz"
