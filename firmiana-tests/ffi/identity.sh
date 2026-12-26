#!/bin/sh
# FFI-a2 targeted: identity against REF (default elmficH1; run from the ffia2 worktree by nq): JS of the jsid programs, C text of a3b-identity
set -u
W=$(cd .. && pwd); B=$W/bin/${BIN:-elmficFA4}; R=$W/bin/${REF:-elmficH1}
S=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-/tmp}/ffia2id.XXXXXX"); trap 'rm -rf "$S"' EXIT
mkdir -p $S/h1 $S/h2; cp -r --reflink=auto $W/elm-home-difftest/0.19.3 $S/h1/; cp -r --reflink=auto $W/elm-home-difftest/0.19.3 $S/h2/
echo "=== jsid vs ${REF:-elmficH1}"; firmiana-tests/jsid.sh $R $B $S/h1 $S/jw > $S/jsid.txt 2>&1; rc1=$?; tail -2 $S/jsid.txt
echo "=== a3b-identity vs ${REF:-elmficH1}"; python3 firmiana-tests/a3b_identity.py --elm $B --ref $R --elm-home $S/h2 --more > $S/a3b.txt 2>&1; rc2=$?; tail -1 $S/a3b.txt
[ $rc1 -eq 0 ] && [ $rc2 -eq 0 ]
