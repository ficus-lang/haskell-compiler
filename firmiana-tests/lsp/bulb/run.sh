#!/bin/sh
# L5 (docs/notes/L5.md): the missing annotation hint in a real VS Code with the extension, headless (as vscode-firmiana/scripts/e2e.sh):
# the light bulb shows with the cursor anywhere on the definition's name, and the hint goes when the buffer gets the annotation,
# before a save.     FIRMIANA=BIN [EXTENSION=DIR] [VSCODE=EXE] sh run.sh          scratch files go to TMPDIR
set -e
here=$(cd "$(dirname "$0")" && pwd)
W=$(cd "$here/../../../.." && pwd)
EXTENSION=${EXTENSION:-$W/vscode-firmiana}
[ -d "$EXTENSION/node_modules" ] || { echo "bulb: no extension with node_modules at $EXTENSION (set EXTENSION)" >&2; exit 2; }
scratch=$(mktemp -d "${TMPDIR:-/tmp}/bulb.XXXXXX")
socket=firmiana-bulb-$$
mkdir -p "$scratch/home" "$scratch/tmp"
cp -r "$W/elm-home-difftest/0.19.3" "$scratch/home/"

systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- \
  timeout 600 weston --backend=headless --socket="$socket" --idle-time=0 >"$scratch/weston.log" 2>&1 &
weston=$!
trap 'kill $weston 2>/dev/null || true; wait $weston 2>/dev/null || true; rm -rf "$scratch"' EXIT
for i in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/$socket" ] && break; sleep 0.1; done

systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 300 env -u DISPLAY -u ELECTRON_RUN_AS_NODE \
  WAYLAND_DISPLAY="$socket" VSCODE="${VSCODE:-/usr/share/code/code}" CODE_ARGS="--ozone-platform=wayland --disable-gpu" \
  FIRMIANA_HOME="$scratch/home" TMPDIR="$scratch/tmp" EXTENSION="$EXTENSION" PROJECTS="${PROJECTS:-$here/../projects}" FIRMIANA="$FIRMIANA" \
  node "$here/runTest.js"
