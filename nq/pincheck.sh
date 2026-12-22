#!/bin/sh
# GATE-FIX 2 (NQ-PIN): nq/pincheck.sh WORKTREE COMMIT WHEN   exit 0 when the worktree is still what the job was queued for:
# HEAD equals COMMIT and no tracked file is changed (untracked files do not count, as in submit.sh). Else prints one line
# "stale: HEAD x (job y) or uncommitted changes, seen WHEN" and exits 1. run.sh calls it before every step and at the end of a
# job, gates.sh steps through a line that gates_subset puts before each step, so a commit made in the worktree of a running job
# (post-44, 21 Dec: a mixed tree, a false fixedpoint failure) stops the job as RESULT=stale instead of testing two trees.
wt=$1; commit=$2; when=$3
head=$(git -C "$wt" rev-parse HEAD 2>/dev/null)
if [ "$head" != "$commit" ] || [ -n "$(git -C "$wt" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
  echo "stale: HEAD ${head:-?} (job $commit) or uncommitted changes, seen $when"
  exit 1
fi
exit 0
