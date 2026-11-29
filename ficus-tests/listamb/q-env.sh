# sourced by the q-*.sh queue steps (run from the worktree root by nq run:FILE): B = the binary of the job's build step
# (nq/bin/<job>-elm of the main checkout's queue), else $LISTAMB_BIN, else bin/elmficLA1; H = a fresh ELM_HOME; T = scratch
R=$(pwd); W=$(dirname "$R"); NQB=$W/ficcus-haskell-compiler/nq/bin/listamb-targeted-elm
B=${LISTAMB_BIN:-}; [ -n "$B" ] || { [ -x "$NQB" ] && B=$NQB || B=$W/bin/elmficLA1; }
T=$(mktemp -d "${CLAUDE_CODE_TMPDIR:-/tmp}/listamb.XXXXXX"); trap 'rm -rf "$T"' EXIT
H=$T/eh; mkdir -p $H; cp -r --reflink=auto $W/elm-home-difftest/0.19.3 $H/
echo "listamb queue step: B=$B"
