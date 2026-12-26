# NQ-E1: keep the E1 twin of an nq job.  Sourced by firmiana-tests/gates.sh; nq_keep_e1 SCRATCH GATEDIR runs before the cleanup of SCRATCH.
# Under nq (GATE_LOGS = NQDIR/logs/JOBNAME, set by nq/run.sh) and when the fixedpoint step passed (its output says
# "fixedpoint: holds" and has no FAIL line), the stage 1 binary SCRATCH/fixedpoint/fp/stage1/project/firmiana-e1 is copied to
# NQDIR/bin/JOBNAME-e1 (the build step's binary is NQDIR/bin/JOBNAME-elm); nothing else is kept.  Outside nq (GATE_LOGS empty) it does nothing.
nq_keep_e1() {
  local s=$1 g=$2 txt bin d name
  [ -n "${GATE_LOGS:-}" ] || return 0
  txt=$g/fixedpoint.txt; bin=$s/fixedpoint/fp/stage1/project/firmiana-e1
  [ -f "$txt" ] && grep -q '^fixedpoint: holds' "$txt" && ! grep -q '^FAIL' "$txt" && [ -f "$bin" ] || return 0
  name=$(basename "$GATE_LOGS"); d=$(dirname "$(dirname "$GATE_LOGS")")/bin
  mkdir -p "$d" && cp "$bin" "$d/$name-e1.tmp$$" && mv -f "$d/$name-e1.tmp$$" "$d/$name-e1" && echo "nq: kept $d/$name-e1"
}
