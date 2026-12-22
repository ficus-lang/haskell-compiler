#!/bin/sh
# build.sh DIR [CC] -- PT-1: countsplit with $ELM (default elmficINTEG27b), trial.py's copies, all compiled with CC (gcc) to DIR/CC-NAME
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); W=$(cd "$HERE/../../.." && pwd); O=$1; CC=${2:-gcc}
ELM=${ELM:-$W/bin/elmficINTEG27b}
CAP="systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 900"
mkdir -p "$O"
[ -f "$O/base.c" ] || (cd "$HERE/../gourdon" && $CAP "$ELM" make src/CountSplit.fic --output="$O/base.c" > "$O/make.log" 2>&1)
python3 "$HERE/trial.py" "$O/base.c" "$O"
# two compilers at a time (the limit of the workspace)
printf '%s\n' ${VARIANTS:-base cull cull-flat cull-ptr cull-fresh steps steps-ptr standin reads reads-steps} |
  $CAP xargs -P2 -I{} "$CC" -std=c99 -O2 -g -mpopcnt -ffp-contract=off "$O/{}.c" -o "$O/$CC-{}" -lm -lpthread
