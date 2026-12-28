#!/bin/bash
# level1.sh -- the Level 1 gate steps from a plain clone: those that need nothing beside this repository, the compiler and
# the usual tools, on a machine with 8 GB, in about an hour.
#   bash firmiana-tests/gates.sh --level1 [COMPILER]       (default: BIN, else the one of `cabal list-bin exe:fmn`)
# Needs gcc, clang (22 or older, with its sanitizer runtime), python3, node and npm; tcc, GMP, and wasi-sdk with wasmtime
# for some steps, which are reported as skipped without them.
# The steps and their expected counts are in steps.txt beside this script; the step commands themselves are those of
# gates.sh.  home.py fetches the package home and Elm 0.19.3 once (LEVEL1_HOME, default ~/.cache/firmiana/level1).
# Env: STEPS="a b" (some of the steps of steps.txt), GATES_MINFREE_GB (default 3), LEVEL1_LOG (default level1.log under TMPDIR).
# Exit status 0 when every step that ran passes.
set -u
WANT=${STEPS:-}; unset STEPS
R=$(cd "$(dirname "$0")/../.." && pwd)
L=$R/firmiana-tests/level1
FMN=${1:-${BIN:-}}
[ -n "$FMN" ] || FMN=$(cd "$R" && cabal list-bin exe:fmn) || exit 2
FMN=$(realpath "$FMN") && [ -x "$FMN" ] || { echo "level1: no compiler at $FMN"; exit 2; }
for c in gcc clang python3 node npm; do command -v $c > /dev/null || { echo "level1: needs $c"; exit 2; }; done
T=$(mktemp -d "${TMPDIR:-/tmp}/level1.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
trap 'exit 143' TERM INT
# the tests fail on any compiler warning and use the sanitizers: ask clang once, not sixty times
printf '#include <sanitizer/asan_interface.h>\nstatic int g;\nint main(void) { g = 1; return 0; }\n' > "$T/probe.c"
clang -Wall -Wextra -Werror -fsanitize=address "$T/probe.c" -o "$T/probe" > "$T/probe.log" 2>&1 || {
  echo "level1: $(command -v clang) cannot run these tests: it needs its sanitizer runtime (compiler-rt), and clang 23 warns about"
  echo "level1: the C the tests compile; use clang 22 or older"; grep -m3 -E 'error|warning' "$T/probe.log"; exit 2; }
# WASM legs: only with both wasi-sdk and wasmtime
[ -n "${WASI_SDK_PATH:-}" ] || { [ -d /opt/wasi-sdk ] && export WASI_SDK_PATH=/opt/wasi-sdk; }
WASM=1; [ -d "${WASI_SDK_PATH:-/nonexistent}" ] && command -v "${WASMTIME:-wasmtime}" > /dev/null || { WASM=0; unset WASI_SDK_PATH; }
H=${LEVEL1_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/firmiana/level1}
python3 "$L/home.py" "$H" || exit 2
H=$(cd "$H" && pwd)
# gates.sh and the harnesses look for bin/, elm-home-difftest/ and targets/c/ beside the checkout: a private folder that has
# them, with the checkout in it as a link.  targets/c stays empty: it only marks the folder (no step of the list reads it).
mkdir -p "$T/ws/bin" "$T/ws/targets/c"
ln -s "$R" "$T/ws/repo"
ln -s "$FMN" "$T/ws/bin/fmn"
ln -s "$H/bin/elm0193" "$T/ws/bin/elm0193"
cp -r --reflink=auto "$H/pkgs" "$T/ws/elm-home-difftest" || exit 2      # a copy: the tests write into a home
ALL=$(sed -n 's/^step \([a-z0-9-]*\);.*/\1/p' "$L/steps.txt" | tr '\n' ' ')
STEPS= ; NOTES= ; SKIPPED=0
for s in ${WANT:-$ALL}; do
  case " $ALL " in *" $s "*) ;; *) echo "level1: $s is not a step of $L/steps.txt"; exit 2 ;; esac
  need=$(sed -n "s/^step $s;.*  needs: //p" "$L/steps.txt")
  lack=
  for n in $need; do
    case $n in
      wasm) [ $WASM = 1 ] || lack="wasi-sdk and wasmtime" ;;
      tcc)  command -v tcc > /dev/null || lack=tcc ;;
      gmp)  pkg-config --exists gmp 2> /dev/null || lack="GMP's development files and pkg-config" ;;
    esac
  done
  if [ -n "$lack" ]; then SKIPPED=$((SKIPPED+1)); NOTES="$NOTES
level1: skipped $s: needs $lack"
  else STEPS="$STEPS $s"; fi
done
STEPS=${STEPS# }
[ -n "$STEPS" ] || { echo "level1: nothing to run$NOTES"; exit 2; }
# the counts for this machine
if [ $WASM = 1 ]; then cp "$L/steps.txt" "$T/counts.txt"
else sed 's/(expected: .*  without wasi-sdk: \(.*\)$/(expected: \1)/' "$L/steps.txt" > "$T/counts.txt"; fi
# the name gates-subset.sh is the one gates.sh lets run more than five steps (as nq and this list do)
python3 "$R/firmiana-tests/affected.py" script --gates "$R/firmiana-tests/gates.sh" --steps "$STEPS" --w "$T/ws" --r "$T/ws/repo" > "$T/gates-subset.sh" || exit 2
export GATES_MINFREE_GB=${GATES_MINFREE_GB:-3}
export GATECACHE_DIR=${GATECACHE_DIR:-$T/gatecache}      # else results/ beside the checkout: a run writes nothing there
LOG=${LEVEL1_LOG:-${TMPDIR:-/tmp}/level1.log}
t0=$(date +%s)
BIN="$T/ws/bin/fmn" bash "$T/gates-subset.sh" 2>&1 | tee "$LOG"
# one leg of a step left out because a tool or folder is missing: named in the summary, the rest of the step is judged
PART='^(SKIP .*\(WASI_SDK_PATH is not set\)|SKIP comparison with gui-host pack: |stackmsg: SKIP Windows )'
PARTS=$(PART="$PART" awk '/^=== /{ s = $2 } $0 ~ ENVIRON["PART"] { sub(/^[a-z0-9-]+: /, ""); print "level1: partly skipped " s ": " $0 }' "$LOG")
sed -E "s/$PART/(left out) &/" "$LOG" > "$T/judged.log"
V=$(python3 "$R/firmiana-tests/gateverdict.py" --log "$T/judged.log" --steps "$STEPS" --gates "$T/counts.txt" --expected "$L/exempt.txt" \
    --failre "$(sed -n "s/^FAILRE='\(.*\)'\$/\1/p" "$R/nq/run.sh")" --end "$(date +%T)")
rc=$?
echo "$V" | sed 's/^/--- verdict: /'
bad=$(echo "$V" | grep -Ec '^[a-z0-9-]+ (fail|missing) ')
[ "$bad" -eq 0 ] || rc=1
echo "$V" | awk '$2 != "pass" && NF { print "level1: FAILED " $0 }'
[ -z "$NOTES" ] || echo "${NOTES:1}"      # without the leading newline
[ -z "$PARTS" ] || echo "$PARTS"
echo "level1: $(echo "$STEPS" | wc -w) steps run, $bad failed, $SKIPPED skipped, $((($(date +%s) - t0) / 60)) minutes; log $LOG"
exit $rc
