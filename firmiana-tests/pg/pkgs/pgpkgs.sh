#!/bin/sh
# pgpkgs.sh (PG-5b, PG-6): the gate step pgpkgs. The WASM compiler of this tree builds the package bundles of the online
# playground (pg_pkgs.py, the page's own stack), then run.py over all 122 curated packages.
#   B=/abs/fmn S=/scratch/dir [RUN=the gate run's scratch] [REPORT=FILE] sh firmiana-tests/pg/pkgs/pgpkgs.sh
# B is the Haskell compiler of this commit (the worktree clean: the stage 1 carries its stamp). From RUN it takes what the steps
# fixedpoint (stage 1) and pgwasm (stage 1, the module) left; what is missing it builds (build.sh: stage 1 ~7 min, WASM ~8 min).
# The failures go to REPORT (default S/failures.txt); the last lines say the time the step took.
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
B=${B:?set B to the Haskell compiler of this commit}; S=${S:?set S to a scratch directory}
RUN=${RUN:-$S}
mkdir -p "$S" || exit 1
t0=$(date +%s)
STAGE1=; WASM=
for d in "$RUN/fixedpoint/fp/stage1" "$RUN/pgwasm/stage1"; do [ -z "$STAGE1" ] && [ -x "$d/project/firmiana-e1" ] && STAGE1=$d; done
for f in "$RUN/pgwasm/pg/fmn.Oz.wasm" "$RUN/pgwasm/pg/fmn.wasm"; do [ -z "$WASM" ] && [ -n "$STAGE1" ] && [ -f "$f" ] && WASM=$f; done
if [ -z "$WASM" ]; then
  env S="$S" STAGE1="$STAGE1" FIRMIANA="$B" OUT="$S/pg" sh "$ROOT/firmiana-tools/pg/build.sh" || { echo "pgpkgs: no WASM compiler (build.sh failed)"; exit 1; }
  STAGE1=${STAGE1:-$S/stage1}
  WASM=$S/pg/fmn.Oz.wasm; [ -f "$WASM" ] || WASM=$S/pg/fmn.wasm
fi
rm -rf "$S/build" "$S/bundle" "$S/run"
rc=0
python3 "$ROOT/firmiana-tools/pg/pg_pkgs.py" --wasm "$WASM" --work "$S/build" --out "$S/bundle" || rc=1
[ -f "$S/bundle/pkg/index.json" ] || { echo "pgpkgs: no bundles"; exit 1; }
python3 "$ROOT/firmiana-tests/pg/pkgs/run.py" --elm "$B" --self "$STAGE1/project/firmiana-e1" --wasm "$WASM" --bundle "$S/bundle" \
  --work "$S/run" --report "${REPORT:-$S/failures.txt}" > "$S/run.log" 2>&1 || rc=1
grep -v "^ok " "$S/run.log" | tail -20
echo "pgpkgs: the step took $(( $(date +%s) - t0 )) s"
exit $rc
