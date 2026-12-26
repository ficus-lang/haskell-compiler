#!/bin/sh
# T1c-3 review 2 (docs/notes/T1C-3-REVIEW.md): the long loop of firmiana-tests/t1c3r/run.py for the night queue.
#   BIN=elmficMT9 nq/submit.sh t1c3r-stress WORKTREE COMMIT run:firmiana-tests/t1c3r/nq.sh
# Runs in the worktree (nq/run.sh: `sh FILE`). Every case, judged as a stress case (--fixed): the job passes on exit status 0 (`0 failed`). For a binary
# from before the fixes (elmficMT4) give T1C3R_ARGS the stress cases only: each run of a hang case costs its whole time limit.
# T1C3R_BIN (default elmficMT9, a name in the workspace's bin/), T1C3R_RUNS (default 60), T1C3R_ARGS (replaces --fixed).
set -eu
R=$(pwd); W=$(dirname "$R"); T=${CLAUDE_CODE_TMPDIR:-/tmp}
H=$(mktemp -d "$T/t1c3r-nq.XXXXXX")     # a private ELM_HOME (reflink copy), removed at the end
trap 'rm -rf "$H"' EXIT
cp -r --reflink=auto "$W/elm-home-difftest/0.19.3" "$H/"
python3 "$R/firmiana-tests/t1c3r/run.py" --elm "$W/bin/${T1C3R_BIN:-elmficMT9}" --elm-home "$H" --runs "${T1C3R_RUNS:-60}" \
  ${T1C3R_ARGS:---fixed}
