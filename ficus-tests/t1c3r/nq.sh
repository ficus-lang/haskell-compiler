#!/bin/sh
# T1c-3 review 2 (docs/notes/T1C-3-REVIEW.md): the long loop of ficus-tests/t1c3r/run.py for the night queue.
#   BIN=elmficMT4 nq/submit.sh t1c3r-stress WORKTREE COMMIT run:ficus-tests/t1c3r/nq.sh
# Runs in the worktree (nq/run.sh: `sh FILE`). The stress cases only: they must be clean, so the job passes on `FAILED 0`. The finding
# cases are left out (each run of a hang case costs its whole time limit); after the fixes, queue them with T1C3R_ARGS="--fixed".
# T1C3R_BIN (default elmficMT4, a name in the workspace's bin/), T1C3R_RUNS (default 60), T1C3R_ARGS (replaces the --only list).
set -eu
R=$(pwd); W=$(dirname "$R"); T=${CLAUDE_CODE_TMPDIR:-/tmp}
H=$(mktemp -d "$T/t1c3r-nq.XXXXXX")     # a private ELM_HOME (reflink copy), removed at the end
trap 'rm -rf "$H"' EXIT
cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$H/"
python3 "$R/ficus-tests/t1c3r/run.py" --elm "$W/bin/${T1C3R_BIN:-elmficMT4}" --elm-home "$H" --runs "${T1C3R_RUNS:-60}" \
  ${T1C3R_ARGS:---only R5Term,R6KillAwait,R7Posted,R8SchedFix,R10Churn,T1c3Lazy}
