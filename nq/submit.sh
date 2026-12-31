#!/bin/sh
# Night queue: submit one job.  [BIN=elmficX|/abs/path] [MINFREE_GB=8] [MERGE_REASON=..] nq/submit.sh NAME WORKTREE COMMIT STEP...
# STEP: build | a step name of WORKTREE/firmiana-tests/gates.sh | run:FILE (sh FILE in the worktree) | affected (GATES-speed2: the
# steps that the files COMMIT changed since its merge base with firmiana can affect, by firmiana-tests/affected.map). See docs/NQ.md.
# A pending job of the same branch (same worktree when detached) is replaced by this one, whatever its name, and moved to replaced/.
set -eu
NQ=${NQ_DIR:-$(cd "$(dirname "$0")" && pwd)}
die() { echo "nq submit: $*" >&2; exit 2; }
[ $# -ge 4 ] || die "usage: [BIN=..] [MINFREE_GB=8] $0 NAME WORKTREE COMMIT STEP..."
NAME=$1; WT=$2; C=$3; shift 3
case $NAME in ''|*[!A-Za-z0-9._-]*) die "NAME may use only A-Z a-z 0-9 . _ -";; esac
WT=$(cd "$WT" 2>/dev/null && pwd) || die "no worktree $2"
COMMIT=$(git -C "$WT" rev-parse -q --verify "$C^{commit}") || die "no commit $C in $WT"
HEAD=$(git -C "$WT" rev-parse HEAD)
[ "$HEAD" = "$COMMIT" ] || die "$WT HEAD is $HEAD, not $COMMIT"
[ -z "$(git -C "$WT" status --porcelain --untracked-files=no)" ] || die "$WT has uncommitted changes"
BRANCH=$(git -C "$WT" symbolic-ref --short -q HEAD || echo detached)
GATES=$WT/firmiana-tests/gates.sh; [ -f "$GATES" ] || GATES=$WT/ficcus-tests/gates.sh; BUILD=; GATE=
ALL=
for s in "$@"; do      # GATES-speed2: `affected` becomes the steps it stands for
  if [ "$s" = affected ]; then
    [ -f "$WT/firmiana-tests/affected.py" ] || die "affected: $WT has no firmiana-tests/affected.py"
    AFF=$(python3 "$WT/firmiana-tests/affected.py" steps --repo "$WT" --rev "$COMMIT") || die "affected: affected.py failed"
    echo "nq submit: affected = ${AFF:-no gate steps}"; ALL="$ALL $AFF"
  else ALL="$ALL $s"; fi
done
set -- $ALL
[ $# -gt 0 ] || { echo "nq submit: nothing to run (no affected step); nothing queued"; exit 0; }
for s in "$@"; do
  case $s in
    build) BUILD=1;;
    run:*) f=${s#run:}; case $f in /*) ;; *) f=$WT/$f;; esac; [ -f "$f" ] || die "no file $f";;
    *[!a-z0-9-]*|'') die "bad step '$s'";;
    *) grep -Eq "^step $s(;| |\$)" "$GATES" 2>/dev/null || die "no step '$s' in $GATES"; GATE=1;;
  esac
done
BIN=${BIN:-}; MINFREE_GB=${MINFREE_GB:-8}
case $MINFREE_GB in ''|*[!0-9]*) die "MINFREE_GB must be a whole number";; esac
[ -z "$GATE" ] || [ -n "$BUILD" ] || [ -n "$BIN" ] || die "gate steps need a build step or BIN"
# GATES-R4a (nq/jobcheck.py): a post job with every step, merged branches with their own affected job, BIN built from these sources
MERGE_REASON=$(printf %s "${MERGE_REASON:-}" | tr '\n' ' ')
python3 "$(dirname "$0")/jobcheck.py" --nq "$NQ" --wt "$WT" --commit "$COMMIT" --name "$NAME" --steps "$*" --bin "$BIN" --merge-reason "$MERGE_REASON" || exit 2
mkdir -p "$NQ/jobs"
# GATES-speed2: a pending job of the same branch (of the same worktree when detached) is replaced: it would go stale (its commit is
# no longer HEAD) or run an older commit. A job of another branch with this NAME is an error, as before.
mkdir -p "$NQ/replaced"
jfield() { sed -n "s/^$1='\\(.*\\)'\$/\\1/p" "$2"; }
mine() { { [ "$BRANCH" != detached ] && [ "$(jfield BRANCH "$1")" = "$BRANCH" ]; } || { [ "$BRANCH" = detached ] && [ "$(jfield BRANCH "$1")" = detached ] && [ "$(jfield WORKTREE "$1")" = "$WT" ]; }; }
for j in "$NQ"/jobs/*-"$NAME".job; do [ -e "$j" ] && ! mine "$j" && die "already pending for branch $(jfield BRANCH "$j"): $j"; done   # checked before anything is moved
for j in "$NQ"/jobs/*.job; do
  [ -e "$j" ] || continue
  jn=$(jfield NAME "$j")
  if mine "$j"; then
    if mv "$j" "$NQ/replaced/" 2>/dev/null; then echo "nq submit: replaced pending job $jn of $BRANCH ($(basename "$j"), now in replaced/)"
    else echo "nq submit: job $jn of $BRANCH started meanwhile; not replaced"; fi
  fi
done
q() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }
F=$NQ/jobs/$(date +%Y%m%d-%H%M%S)-$NAME.job
{ echo "NAME=$(q "$NAME")"; echo "WORKTREE=$(q "$WT")"; echo "BRANCH=$(q "$BRANCH")"
  echo "COMMIT=$COMMIT"; echo "STEPS=$(q "$*")"; echo "BIN=$(q "$BIN")"
  echo "MINFREE_GB=$MINFREE_GB"; echo "MERGE_REASON=$(q "$MERGE_REASON")"; echo "SUBMITTED=$(q "$(date '+%F %T')")"; } > "$F.tmp"
mv "$F.tmp" "$F"; echo "queued $F"
