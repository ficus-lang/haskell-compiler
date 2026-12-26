#!/bin/sh
# TIMING-1: the nq job timing1 (steps: build run:firmiana-tests/timing1/run.sh). Tables: W/results/timing1/TIMING-1.md.
cd "$(dirname "$0")/../.." || exit 1
export CLAUDE_CODE_TMPDIR=/home/gordon/claude-tmp PYTHONDONTWRITEBYTECODE=1
S=${S:-/home/gordon/claude-tmp/timing1-work}
export S TMPDIR="$S"
mkdir -p "$S"
exec python3 -B firmiana-tests/timing1/run.py "$@"
