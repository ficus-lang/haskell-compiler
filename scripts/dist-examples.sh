#!/bin/bash
# FFI-GUIDE: copies the GUI host's example projects into a tarball stage: sources only, no elm-stuff, build output or binaries
# (a file with a NUL byte), no dot files.
# usage: scripts/dist-examples.sh EXAMPLES_DIR DEST_DIR     (called by dist.sh)
set -eu
SRC=$1; DEST=$2
(cd "$SRC" && find . \( -name elm-stuff -o -name build -o -name dist -o -name node_modules -o -name '.?*' \) -prune -o -type f -print) |
while IFS= read -r f; do
  case $f in
    *.gui|*.exe|*.o|*.a|*.so|*.dll|*.wasm|*.mjs|*/index.html|*.ffi.json) continue ;;
  esac
  # binaries of any name (a program built with --output=NAME): an empty pattern match fails on a NUL byte
  [ ! -s "$SRC/$f" ] || LC_ALL=C grep -qI '' "$SRC/$f" || continue
  mkdir -p "$DEST/$(dirname "$f")"
  cp "$SRC/$f" "$DEST/$f"
done
