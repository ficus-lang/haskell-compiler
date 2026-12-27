#!/bin/sh
# submit-set5.sh [--print] COMMIT BIN -- queue the timing sets of BENCH-SET5, one job each, in this order:
# gate8, clbg, morphic, js, compile. Each job gets a detached worktree of its own, ficcus-haskell-compiler-set5-SET
# beside this one (a job's worktree must stay at its commit while it runs). BIN: the compiler to time, a name in bin/
# or a path. --print: only show the commands.
#
# Before: PINNED of bench/harness/compileset.py names the self-hosted twin of BIN, and COMMIT holds that.
# MERGE_REASON (nq/submit.sh) has a default; NQ_SUBMIT is the submit script of the queue the runner reads.
set -eu
die() { echo "submit-set5: $*" >&2; exit 2; }
PRINT=
if [ "${1:-}" = --print ]; then PRINT=1; shift; fi
[ $# -eq 2 ] || die "usage: $0 [--print] COMMIT BIN"
REPO=$(cd "$(dirname "$0")/../.." && pwd)
WORK=$(dirname "$REPO")
C=$(git -C "$REPO" rev-parse -q --verify "$1^{commit}") || die "no commit $1"
BIN=$2
case $BIN in /*) BINPATH=$BIN;; *) BINPATH=$WORK/bin/$BIN;; esac
[ -x "$BINPATH" ] || die "no compiler $BINPATH"
SUBMIT=${NQ_SUBMIT:-$WORK/ficcus-haskell-compiler/nq/submit.sh}
[ -f "$SUBMIT" ] || die "no $SUBMIT"
MERGE_REASON=${MERGE_REASON:-"BENCH-SET5 timing sets: only the gate step benchtime runs; the merged heads had their own jobs"}

PINNED=$(git -C "$REPO" show "$C:bench/harness/compileset.py" | sed -n 's/^PINNED = os.path.join(WORK, "bin", "\(.*\)")$/\1/p')
if [ ! -x "$WORK/bin/$PINNED" ]; then
  [ -n "$PRINT" ] || die "PINNED of $C is bin/$PINNED, which does not exist (set it at the merge)"
  echo "submit-set5: note: PINNED is bin/$PINNED, which does not exist (set it at the merge)" >&2
fi

run() {   # show the command, and run it unless --print
  if [ -n "$PRINT" ]; then echo "$*"; else "$@"; fi
}

first=1
for set in gate8 clbg morphic js compile; do
  wt=$WORK/ficcus-haskell-compiler-set5-$set
  if [ -d "$wt" ]; then
    if grep -qs "^WORKTREE='$wt'\$" "$(dirname "$SUBMIT")"/jobs/*.job "$(dirname "$SUBMIT")"/running/*.job; then
      die "a job of $wt is pending or running"
    fi
    [ -z "$(git -C "$wt" status --porcelain --untracked-files=no)" ] || die "$wt has uncommitted changes"
    run git -C "$wt" checkout -q --detach "$C"
  else
    run git -C "$REPO" worktree add -q --detach "$wt" "$C"
  fi
  [ -n "$first" ] || run sleep 1     # the queue orders jobs by the second they were submitted
  first=
  run env "BIN=$BIN" "MERGE_REASON=$MERGE_REASON" sh "$SUBMIT" "benchtime-$set" "$wt" "$C" benchtime
done
