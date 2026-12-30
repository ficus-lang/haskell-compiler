#!/bin/sh
# CONTRIB-B: Level 1 (gates.sh --level1) from a fresh clone of the job's commit, outside the workspace, with the compiler that
# this nq job built (NAME-elm in the main tree's nq/bin). A run: step of nq: started in the worktree, under the exclusive lock
# (gates.sh inside sees the lock and takes no step locks).
set -e
R=$(pwd); W=$(cd "$R/.." && pwd); C=$W/ficcus-haskell-compiler/nq/bin/contribb-elm; D=$(mktemp -d /home/gordon/claude-tmp/contribb-l1-XXXXXX)
trap 'rm -rf "$D"' EXIT
git clone -q --no-local -b "$(git symbolic-ref --short HEAD)" "$R" "$D/clone"
cd "$D/clone"
echo "== fresh clone at $(git rev-parse --short=9 HEAD), $(date +%T)"
# the package home is a cache by design: home.py checks what is there and fetches only what is missing
export LEVEL1_HOME=/home/gordon/claude-tmp/l1/home TMPDIR="$D" LEVEL1_LOG="$W/results/contribb-level1.log"
mkdir -p "$W/results"
systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 9000 bash firmiana-tests/gates.sh --level1 "$C"
echo "== done $(date +%T)"
