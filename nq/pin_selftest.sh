#!/bin/bash
# GATE-FIX 2 (NQ-PIN) self-test: nq/pin_selftest.sh  (queue it as `run:nq/pin_selftest.sh`; about 15 seconds, no compiler)
# A scratch repository with a dummy gates.sh whose step b (or d) commits in the worktree, or changes a tracked file, while the job
# runs; this directory's run.sh must stop the job as RESULT=stale and name the step that saw it, and pass an untouched job.
set -u
D=$(cd "$(dirname "$0")" && pwd); RUN=$D/run.sh
T=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/nqpin.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/nq/jobs" "$T/wt/firmiana-tests"; cd "$T/wt" || exit 2
git init -q -b main . && git config user.name t && git config user.email t@t
cat > firmiana-tests/gates.sh <<'G'
#!/bin/bash
W=$(cd "$(dirname "$0")/../.." && pwd); R=${R:-$(cd "$(dirname "$0")/.." && pwd)}
LOCK=/nonexistent
step() { echo "=== $1 $(date +%T)"; }
step a; echo "a ok"
step b; echo "b ok"; case $MODE in commit) git -C $R commit -q --allow-empty -m mid;; dirty) echo x >> $R/f.txt;; esac
step c; echo "c ok"
step d; echo "d ok"; [ "$MODE" = lastcommit ] && git -C $R commit -q --allow-empty -m late
step summary; echo done
G
echo hi > f.txt; echo "echo runfile ok" > run1.sh; git add -A; git commit -qm init; INIT=$(git rev-parse HEAD)
n=0; bad=0
check() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else bad=$((bad + 1)); echo "FAIL $1: got '$2', want '$3'"; fi; }
# mode, steps, run:, wanted RESULT, wanted step named in STALE (empty: none)
case_() {
  mode=$1; steps=$2; want=$3; at=$4
  git -C "$T/wt" reset -q --hard "$INIT"; rm -f "$T"/nq/failed/* "$T"/nq/done/*
  { echo "NAME='t$mode'"; echo "WORKTREE='$T/wt'"; echo "BRANCH='main'"; echo "COMMIT=$INIT"; echo "STEPS='$steps'"; echo "BIN=''"
    echo "MINFREE_GB=1"; echo "SUBMITTED='now'"; echo "MERGE_REASON=''"; } > "$T/nq/jobs/20261222-000000-t$mode.job"
  MODE=$mode NQ_DIR=$T/nq NQ_LOCK=$T/lock NQ_JOBS=1 sh "$RUN" --once > "$T/out.$mode" 2>&1
  f=$T/nq/done/t$mode.summary
  check "$mode: RESULT" "$(sed -n 's/^RESULT=//p' "$f")" "$want"
  [ -z "$at" ] || check "$mode: names the step" "$(sed -n 's/^STALE=.*seen //p' "$f")" "$at"
  [ "$want" = stale ] && check "$mode: job in failed/" "$(ls "$T/nq/failed" | grep -c "t$mode")" 1
}
case_ none "a b c d summary run:run1.sh" pass ""
case_ commit "a b c d summary" stale "before step c"
case_ dirty "a b c d summary" stale "before step c"
case_ lastcommit "a d run:run1.sh" stale "before step run:run1.sh"
case_ lastcommit "a d" stale "at the end of the job"
echo "nqpin: $n checks, $bad failed"
[ $bad -eq 0 ]
