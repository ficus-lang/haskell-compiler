#!/bin/sh
# OWN-MEM: Level 1 (gates.sh --level1) from a fresh clone of the job's commit, outside the workspace, on the model of a small
# machine (small-machine.sh: 6.5 GiB for everything, no swap, CPUs 0-7, no scope outside it). The compiler is the one that the
# job's build step made (NAME-elm in the main tree's nq/bin, NAME = ownmem). A run: step of nq: started in the worktree, under
# the exclusive lock (gates.sh inside sees the lock and takes no step locks).
# By hand, under the same lock: STEPS="a b" COMPILER=/path/fmn sh nq/jobs-extra/ownmem-level1.sh
set -e
R=$(pwd); W=$(cd "$R/.." && pwd); C=${COMPILER:-$W/ficcus-haskell-compiler/nq/bin/ownmem-elm}
[ -x "$C" ] || { echo "ownmem-level1: no compiler at $C"; exit 2; }
D=$(mktemp -d /home/gordon/claude-tmp/ownmem-l1-XXXXXX); du_pid=
trap '[ -z "$du_pid" ] || kill "$du_pid" 2> /dev/null; rm -rf "$D"' EXIT
git clone -q --no-local -b "$(git symbolic-ref --short HEAD)" "$R" "$D/clone"
cd "$D/clone"
echo "== fresh clone at $(git rev-parse --short=9 HEAD), $(date +%T), steps: ${STEPS:-all}"
# the package home is a cache by design: home.py checks what is there and fetches only what is missing
mkdir -p "$D/tmp/gates" "$W/results"
export LEVEL1_HOME=/home/gordon/claude-tmp/l1/home TMPDIR="$D/tmp" S="$D/tmp/gates" LEVEL1_LOG="$W/results/ownmem-level1.log"
# the work folder's largest size: where TMPDIR is a tmpfs (/tmp on some systems) these files are memory too
( top=0; while sleep 10; do n=$(du -sm "$D/tmp" 2> /dev/null | cut -f1); [ "${n:-0}" -le "$top" ] || { top=$n; echo "$top" > "$D/du"; }; done ) &
du_pid=$!
rc=0
sh nq/jobs-extra/small-machine.sh timeout 21600 bash firmiana-tests/gates.sh --level1 "$C" || rc=$?
echo "ownmem-level1: work files (TMPDIR) at most $(cat "$D/du" 2> /dev/null || echo 0) MiB"
echo "== done $(date +%T), exit $rc"
exit $rc
