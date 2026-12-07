#!/bin/bash
# DIST-1: builds ficus-<version>-linux-x86_64.tar.gz (bin/ficus, docs/guide, LICENSE, README-TESTERS.md).
# GUI-R1: and, for `make --output=NAME.gui`, share/ficus/gui-host, the link bin/ficus-gui and docs/TESTERS-GUI.md, from the
# release build of gui-host (`make release` there). GUI_HOST_DIR names that folder (default ../gui-host; when it is named,
# a missing file is an error, else the tarball is built without the GUI host, with a note).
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
# the GUI host is x86-64 Linux only, as this tarball is
GUI=${GUI_HOST_DIR:-$R/../gui-host}
if [ -x "$GUI/dist/gui-host" ] && [ -f "$GUI/docs/TESTERS-GUI.md" ]; then
  readelf -h "$GUI/dist/gui-host" | grep -q 'X86-64' || { echo "dist.sh: $GUI/dist/gui-host is not an x86-64 binary" >&2; exit 1; }
  mkdir -p "$STAGE/$NAME/share/ficus"
  install -m755 "$GUI/dist/gui-host" "$STAGE/$NAME/share/ficus/gui-host"
  ln -s ../share/ficus/gui-host "$STAGE/$NAME/bin/ficus-gui"
  cp "$GUI/docs/TESTERS-GUI.md" "$STAGE/$NAME/docs/TESTERS-GUI.md"
elif [ -n "${GUI_HOST_DIR:-}" ]; then
  echo "dist.sh: no dist/gui-host or docs/TESTERS-GUI.md in $GUI_HOST_DIR" >&2; exit 1
else
  echo "dist.sh: note: no $GUI/dist/gui-host: the tarball has no GUI host, and ficus --output=NAME.gui will not work from it" >&2
fi
mkdir -p "$OUT"
[ -z "$KIT" ] || cp "$KIT" "$OUT/ficus-$VERSION-relink.tar.gz"
tar --owner=0 --group=0 --numeric-owner --sort=name -C "$STAGE" -czf "$OUT/$NAME.tar.gz" "$NAME"
echo "$OUT/$NAME.tar.gz"
