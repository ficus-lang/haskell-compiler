#!/bin/bash
# PREVIEW-3: the Windows files of the GUI host, for `make --target=win64 --output=NAME.gui` (and win64-wasm), into share/firmiana/ of a
# staged tarball folder: gui-host.exe, gui-native-win64/ (libfmngui.a, fmn_host.h, link.txt), WebView2-LICENSE.txt and
# WebView2-NOTICE.txt, all from GUI_HOST/dist. All or none: an error when GUI_HOST_DIR is set and one is missing, else a note.
# When they are packed and the stage has THIRD-PARTY-NOTICES, THIRD-PARTY-NOTICES-WINDOWS is added to it.
# usage: scripts/dist-gui-win.sh GUI_HOST STAGE_DIR     (called by dist.sh)
set -eu
GUI=$1; S=$2
FILES='gui-host.exe gui-native-win64/libfmngui.a gui-native-win64/fmn_host.h gui-native-win64/link.txt WebView2-LICENSE.txt WebView2-NOTICE.txt'
missing=; for f in $FILES; do [ -f "$GUI/dist/$f" ] || missing="$missing $f"; done
if [ -n "$missing" ]; then
  [ -z "${GUI_HOST_DIR:-}" ] || { echo "dist.sh: missing in $GUI_HOST_DIR/dist:$missing" >&2; exit 1; }
  echo "dist.sh: note: missing in $GUI/dist:$missing: the tarball has no Windows files of the GUI host, and --target=win64 cannot make a .gui from it" >&2
  exit 0
fi
[ "$(head -c2 "$GUI/dist/gui-host.exe")" = MZ ] || { echo "dist.sh: $GUI/dist/gui-host.exe is not a Windows program" >&2; exit 1; }
mkdir -p "$S/share/firmiana/gui-native-win64"
for f in $FILES; do install -m644 "$GUI/dist/$f" "$S/share/firmiana/$f"; done
chmod 755 "$S/share/firmiana/gui-host.exe"
if [ -f "$S/THIRD-PARTY-NOTICES" ]; then
  sed -i 's/^\( 9\. CodeMirror and its helper packages.*\)$/\1\n10. Files for Windows apps in share\/firmiana\/ (not in the binary)/' "$S/THIRD-PARTY-NOTICES"
  cat "$(dirname "$0")/THIRD-PARTY-NOTICES-WINDOWS" >> "$S/THIRD-PARTY-NOTICES"
fi
