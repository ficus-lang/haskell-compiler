#!/bin/sh
# dry-set5.sh [SET[:ROW,ROW...]]... -- BENCH-SET5's sets one after the other, all with --dry (every program built and run
# once, output checked, no times, no wait for a quiet machine): gate8 clbg morphic js compile, or the sets given; after
# SET: the rows of that set to take (a name of benchtime.txt). Each set has its own exit status and the minutes of its
# builds and of its runs; a set that fails does not stop the others. Exit 1 when a set failed.
#
# A job of the night queue runs it: nq/submit.sh set5-dry WORKTREE COMMIT run:bench/harness/dry-set5.sh
# BIN: the compiler, a name in bin/ or a path (the queue does not export it: the default is the one of BENCH-SET5).
# OUT: where the results go, one folder benchtime-SET each (default: the workspace's bench/results/set5-dry).
# GATE_PY: stands in for gate.py (test_dry_set5.py).
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd)
WORK=$(dirname "$REPO")
BIN=${BIN:-elmficINTEG42}
case $BIN in /*) ;; *) BIN=$WORK/bin/$BIN;; esac
OUT=${OUT:-$WORK/bench/results/set5-dry}
GATE_PY=${GATE_PY:-$REPO/bench/harness/gate.py}
[ -x "$BIN" ] || { echo "dry-set5: no compiler $BIN" >&2; exit 2; }
S=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/set5-dry.XXXXXX") || exit 2
trap 'rm -rf "${S:?}"' EXIT
export TMPDIR="$S"
mkdir -p "$OUT"
[ $# -gt 0 ] || set -- gate8 clbg morphic js compile

minutes() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1f", (b - a) / 60 }'; }
: > "$S/table"
failed=0
for arg in "$@"; do
  set_=${arg%%:*}
  rows=
  case $arg in *:*) rows=${arg#*:};; esac
  echo "=== dry-set5: set $set_ ${rows:+(rows $rows) }$(date +%T)"
  t0=$(date +%s)
  # gate.py's own line "all programs built" is where the builds end and the runs begin
  { python3 -B "$GATE_PY" benchtime --set "$set_" --elm "$BIN" --work "$S/work" --results "$OUT" \
      --logs "$OUT/benchtime-$set_" --dry ${rows:+--rows "$rows"} 2>&1; echo $? > "$S/status"; } |
    while IFS= read -r line; do
      printf '%s\n' "$line"
      case $line in "benchtime: set $set_, "*"all programs built") date +%s > "$S/built-$set_";; esac
    done
  end=$(date +%s)
  status=$(cat "$S/status" 2>/dev/null || echo '?')
  if [ -f "$S/built-$set_" ]; then
    built=$(cat "$S/built-$set_")
    builds=$(minutes "$t0" "$built")
    runs=$(minutes "$built" "$end")
  else
    builds=$(minutes "$t0" "$end")
    runs=-
  fi
  [ "$status" = 0 ] || failed=$((failed + 1))
  echo "dry-set5: set $set_: exit $status, builds $builds min, runs $runs min" | tee -a "$S/table"
  rm -rf "${S:?}/work" "${S:?}/status"
done
echo "=== dry-set5: summary"
cat "$S/table"
echo "dry-set5: $# sets, $failed failed, results in $OUT"
[ "$failed" -eq 0 ]
