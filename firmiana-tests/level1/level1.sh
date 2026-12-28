#!/bin/bash
# level1.sh -- the Level 1 gate steps from a plain clone: those that need nothing beside this repository, the compiler and
# the usual tools, on a machine with 8 GB.
#   bash firmiana-tests/level1/level1.sh [COMPILER]        (default: the one of `cabal list-bin exe:fmn`)
# The steps and their expected counts are in steps.txt beside this script; the step commands themselves are those of
# gates.sh.  home.py fetches the package home and Elm 0.19.3 once (LEVEL1_HOME, default ~/.cache/firmiana/level1).
# Env: STEPS="a b" (some of the steps), GATES_MINFREE_GB (default 3), LEVEL1_LOG (default level1.log under TMPDIR).
# Exit status 0 when every step passes.
set -u
R=$(cd "$(dirname "$0")/../.." && pwd)
L=$R/firmiana-tests/level1
FMN=${1:-${BIN:-}}
[ -n "$FMN" ] || FMN=$(cd "$R" && cabal list-bin exe:fmn) || exit 2
FMN=$(realpath "$FMN") && [ -x "$FMN" ] || { echo "level1: no compiler at $FMN"; exit 2; }
H=${LEVEL1_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/firmiana/level1}
python3 "$L/home.py" "$H" || exit 2
H=$(cd "$H" && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/level1.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
trap 'exit 143' TERM INT
# gates.sh and the harnesses look for bin/, elm-home-difftest/ and targets/c/ beside the checkout: a private folder that has
# them, with the checkout in it as a link.  targets/c stays empty: it only marks the folder (no step of the list reads it).
mkdir -p "$T/ws/bin" "$T/ws/targets/c"
ln -s "$R" "$T/ws/repo"
ln -s "$FMN" "$T/ws/bin/fmn"
ln -s "$H/bin/elm0193" "$T/ws/bin/elm0193"
cp -r --reflink=auto "$H/pkgs" "$T/ws/elm-home-difftest" || exit 2      # a copy: the tests write into a home
STEPS=${STEPS:-$(sed -n 's/^step \([a-z0-9-]*\);.*/\1/p' "$L/steps.txt" | tr '\n' ' ')}
# the name gates-subset.sh is the one gates.sh lets run more than five steps (as nq and this list do)
python3 "$R/firmiana-tests/affected.py" script --gates "$R/firmiana-tests/gates.sh" --steps "$STEPS" --w "$T/ws" --r "$T/ws/repo" > "$T/gates-subset.sh" || exit 2
export GATES_MINFREE_GB=${GATES_MINFREE_GB:-3}
LOG=${LEVEL1_LOG:-${TMPDIR:-/tmp}/level1.log}
t0=$(date +%s)
BIN="$T/ws/bin/fmn" bash "$T/gates-subset.sh" 2>&1 | tee "$LOG"
V=$(python3 "$R/firmiana-tests/gateverdict.py" --log "$LOG" --steps "$STEPS" --gates "$L/steps.txt" --expected "$L/exempt.txt" \
    --failre "$(sed -n "s/^FAILRE='\(.*\)'\$/\1/p" "$R/nq/run.sh")" --end "$(date +%T)" --allow-skip)
rc=$?
echo "$V" | sed 's/^/--- verdict: /'
bad=$(echo "$V" | grep -Ec '^[a-z0-9-]+ (fail|missing) ')
[ "$bad" -eq 0 ] || rc=1
echo "level1: $(echo "$STEPS" | wc -w) steps, $bad failed, $((($(date +%s) - t0) / 60)) minutes; log $LOG"
exit $rc
