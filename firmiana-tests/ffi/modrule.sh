#!/bin/sh
# FFI-a2 targeted (nq run: step, no arguments; gates.sh has no modrule step): firmiana-tests/modrule.sh with BIN (default
# elmficFA4), no old binary, and a fresh copy of the package cache of elm-home-difftest (run from the ffia2 worktree)
set -u
W=$(cd .. && pwd); B=$W/bin/${BIN:-elmficFA4}
S=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-/tmp}/ffia2mr.XXXXXX"); trap 'rm -rf "$S"' EXIT
mkdir -p $S/h; cp -r --reflink=auto $W/elm-home-difftest/0.19.3 $S/h/
sh firmiana-tests/modrule.sh $B - $S/h $S/w
