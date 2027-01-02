#!/bin/bash
# DIST-1: builds firmiana-<version>-linux-x86_64.tar.gz (bin/fmn, docs/guide, docs/KNOWN-ISSUES.md, LICENSE, README.md).
# RELEASE-2: the packed kit is then looked at by scripts/kitcheck.py (links, names, paths); the Windows kit is scripts/dist-win.sh.
# FFI-GUIDE: also share/firmiana/include/fmn_ffi.h, and docs/examples/ from GUI_HOST_DIR/examples (dist-examples.sh).
# GUI-R1: and, for `make --output=NAME.gui` and `fmn gui` (G1), share/firmiana/gui-host and docs/DESKTOP-APPS.md, from the
# release build of gui-host (`make release` there). GUI_HOST_DIR names that folder (default ../gui-host; when it is named,
# a missing file is an error, else the tarball is built without the GUI host, with a note).
# With the host goes its service list, share/firmiana/gui-host-services.txt (the compiler checks gui.json against it), from the
# host's dist/, else its build/ (`make`); absent, it is left out in the same way, and gui.json is then checked for shape only.
# For a native .gui (the default; --target=wasm gives the WASM app) also share/firmiana/gui-native/ (fmn_host.h, libfmngui.a, link.txt) from the host's dist/gui-native/,
# left out in the same way when one of the three is missing.
# The host's Windows files (gui-host.exe, gui-native-win64/, the two WebView2 texts) go the same way: scripts/dist-gui-win.sh.
# MAC-1: on macOS it builds firmiana-<version>-macos-arm64.tar.gz: README-MACOS.md replaces two sections of README.md (requirements, unpacking), the notices
# get a macOS head and need no relink kit (they point to the public source), and --static does not apply.
# usage: scripts/dist.sh [--static] [OUT_DIR]      (default: ./dist-out)
# --static builds the static binary first (scripts/dist-static.sh, into OUT_DIR/static); that is what is released.
# A static binary (also one named by FIRMIANA_BIN) is packed with THIRD-PARTY-NOTICES, and the relink kit beside it is copied to
# OUT_DIR/firmiana-<version>-relink.tar.gz: keep that for as long as the offer in the notices runs, do not put it in the tarball.
# FIRMIANA_BIN=path uses that binary instead of building one; the commit and date in `fmn version` are those the binary was built with
# (touch compiler/src/Firmiana/BuildInfo.hs before building to refresh them).
set -eu
R=$(cd "$(dirname "$0")/.." && pwd); cd "$R"
STATIC=; if [ "${1:-}" = --static ]; then STATIC=1; shift; fi
MAC=; [ "$(uname -s)" != Darwin ] || MAC=1
if [ -n "$MAC" ]; then
  [ -z "$STATIC" ] || { echo "dist.sh: --static is for Linux" >&2; exit 1; }
  mkdir -p "${1:-$R/dist-out}"; OUT=$(cd "${1:-$R/dist-out}" && pwd)     # macOS realpath has no -m
else OUT=$(realpath -m "${1:-$R/dist-out}"); fi
VERSION=$(sed -n 's/^firmianaVersion = "\(.*\)"$/\1/p' compiler/src/Firmiana/Dist.hs)
[ -n "$VERSION" ] || { echo "dist.sh: cannot read the version from compiler/src/Firmiana/Dist.hs" >&2; exit 1; }
if [ -n "$STATIC" ]; then
  [ -z "${FIRMIANA_BIN:-}" ] || { echo "dist.sh: give --static or FIRMIANA_BIN, not both" >&2; exit 1; }
  scripts/dist-static.sh "$OUT/static" >&2; FIRMIANA_BIN=$OUT/static/fmn
fi
if [ -n "${FIRMIANA_BIN:-}" ]; then BIN=$FIRMIANA_BIN; else
  # the commit and date are compiled in (Firmiana.BuildInfo): change that file for the build so they are taken again, restore it after
  echo "-- stamp $(date +%s)" >> compiler/src/Firmiana/BuildInfo.hs; trap 'git checkout -q -- compiler/src/Firmiana/BuildInfo.hs' EXIT
  cabal -j1 build exe:fmn --ghc-options="+RTS -M6g -RTS" >&2
  BIN=$(cabal list-bin exe:fmn)
fi
[ -x "$BIN" ] || { echo "dist.sh: no binary at $BIN" >&2; exit 1; }
NAME=firmiana-$VERSION-linux-x86_64
[ -z "$MAC" ] || NAME=firmiana-$VERSION-macos-arm64
STAGE=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/dist.XXXXXX"); trap 'rm -rf "$STAGE"; git checkout -q -- compiler/src/Firmiana/BuildInfo.hs' EXIT
mkdir -p "$STAGE/$NAME/bin" "$STAGE/$NAME/docs"
install -m755 "$BIN" "$STAGE/$NAME/bin/fmn"
strip "$STAGE/$NAME/bin/fmn" 2>/dev/null || true
# the guide chapters that ship; the test markers of the examples are left out
mkdir "$STAGE/$NAME/docs/guide"
for f in docs/guide/0[0-8]-*.md; do sed '/^<!-- guide/d' "$f" > "$STAGE/$NAME/docs/guide/$(basename "$f")"; done
cp docs/KNOWN-ISSUES.md "$STAGE/$NAME/docs/"
cp LICENSE "$STAGE/$NAME/LICENSE"
# FFI-GUIDE, FFI-inc: the header of a C shim; fmn passes this folder to the C compiler (terminal/src/FfiInclude.hs)
mkdir -p "$STAGE/$NAME/share/firmiana/include"
install -m644 runtime/fmn_ffi.h "$STAGE/$NAME/share/firmiana/include/"
if [ -n "$MAC" ]; then
  # from "## Requirements" up to "## A first program" the text is the macOS one
  # and the section on desktop and Windows apps is left out (there are none on macOS)
  awk -v mac=scripts/README-MACOS.md '/^## Requirements/ { while ((getline l < mac) > 0) print l; skip = 1; next }
    /^## Desktop and Windows apps/ { skip = 1; next }
    /^## (A first program|The guide)/ { skip = 0 } !skip' scripts/README.md | sed "s/@VERSION@/$VERSION/g" > "$STAGE/$NAME/README.md"
else
  sed "s/@VERSION@/$VERSION/g" scripts/README.md > "$STAGE/$NAME/README.md"
fi
# the notices list what is linked into the static build (scripts/dist-static.sh); regenerate them when its libraries change
KIT=
if [ -n "$MAC" ]; then
  perl scripts/mac-notices.pl < scripts/THIRD-PARTY-NOTICES | sed "s/@VERSION@/$VERSION/g" > "$STAGE/$NAME/THIRD-PARTY-NOTICES"
elif readelf -l "$BIN" | grep -q INTERP; then
  echo "dist.sh: note: $BIN is dynamically linked: README.md describes the static build, and no THIRD-PARTY-NOTICES is packed" >&2
else
  sed "s/@VERSION@/$VERSION/g" scripts/THIRD-PARTY-NOTICES > "$STAGE/$NAME/THIRD-PARTY-NOTICES"
  KIT=$(dirname "$BIN")/firmiana-relink.tar.gz
  [ -f "$KIT" ] || { echo "dist.sh: no relink kit at $KIT (needed for the GMP offer)" >&2; exit 1; }
fi
# the GUI host is x86-64 Linux only: the macOS tarball never has it
GUI=${GUI_HOST_DIR:-$R/../gui-host}
if [ -n "$MAC" ]; then
  :
elif [ -x "$GUI/dist/gui-host" ] && [ -f "$GUI/docs/DESKTOP-APPS.md" ]; then
  readelf -h "$GUI/dist/gui-host" | grep -q 'X86-64' || { echo "dist.sh: $GUI/dist/gui-host is not an x86-64 binary" >&2; exit 1; }
  mkdir -p "$STAGE/$NAME/share/firmiana"
  install -m755 "$GUI/dist/gui-host" "$STAGE/$NAME/share/firmiana/gui-host"
  cp "$GUI/docs/DESKTOP-APPS.md" "$STAGE/$NAME/docs/DESKTOP-APPS.md"
  SERVICES=$GUI/dist/gui-host-services.txt; [ -f "$SERVICES" ] || SERVICES=$GUI/build/gui-host-services.txt
  if [ -f "$SERVICES" ]; then
    install -m644 "$SERVICES" "$STAGE/$NAME/share/firmiana/gui-host-services.txt"
  elif [ -n "${GUI_HOST_DIR:-}" ]; then
    echo "dist.sh: no gui-host-services.txt in $GUI_HOST_DIR/dist or $GUI_HOST_DIR/build" >&2; exit 1
  else
    echo "dist.sh: note: no gui-host-services.txt in $GUI/dist or $GUI/build: the tarball has no service list, and fmn does not check gui.json's service names" >&2
  fi
  NATIVE=$GUI/dist/gui-native
  if [ -f "$NATIVE/fmn_host.h" ] && [ -f "$NATIVE/libfmngui.a" ] && [ -f "$NATIVE/link.txt" ]; then
    mkdir "$STAGE/$NAME/share/firmiana/gui-native"
    install -m644 "$NATIVE/fmn_host.h" "$NATIVE/libfmngui.a" "$NATIVE/link.txt" "$STAGE/$NAME/share/firmiana/gui-native/"
  elif [ -n "${GUI_HOST_DIR:-}" ]; then
    echo "dist.sh: no fmn_host.h, libfmngui.a and link.txt in $GUI_HOST_DIR/dist/gui-native" >&2; exit 1
  else
    echo "dist.sh: note: no complete $NATIVE: the tarball has no gui-native, and fmn --output=NAME.gui works from it only with --target=wasm" >&2
  fi
elif [ -n "${GUI_HOST_DIR:-}" ]; then
  echo "dist.sh: no dist/gui-host or docs/DESKTOP-APPS.md in $GUI_HOST_DIR" >&2; exit 1
else
  echo "dist.sh: note: no $GUI/dist/gui-host: the tarball has no GUI host, and fmn --output=NAME.gui will not work from it" >&2
fi
[ -n "$MAC" ] || "$R/scripts/dist-gui-win.sh" "$GUI" "$STAGE/$NAME"
# FFI-GUIDE: the GUI host's example projects, when they are there (desktop apps: not on macOS)
if [ -z "$MAC" ] && [ -d "$GUI/examples" ]; then
  scripts/dist-examples.sh "$GUI/examples" "$STAGE/$NAME/docs/examples"
fi
mkdir -p "$OUT"
[ -z "$KIT" ] || cp "$KIT" "$OUT/firmiana-$VERSION-relink.tar.gz"
if [ -n "$MAC" ]; then
  COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel -C "$STAGE" -czf "$OUT/$NAME.tar.gz" "$NAME"     # bsdtar
else
tar --owner=0 --group=0 --numeric-owner --sort=name -C "$STAGE" -czf "$OUT/$NAME.tar.gz" "$NAME"
fi
python3 scripts/kitcheck.py "$OUT/$NAME.tar.gz" >&2
echo "$OUT/$NAME.tar.gz"
