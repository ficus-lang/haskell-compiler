# time.sh: the cycles of the self-hosted compiler with STR-4 on against off (nq step run:bench/strgrow/time.sh; it holds the gate lock). About 45 minutes.
#   [BIN=elmficSTR4] [IN=DIR with project and home: the translated compiler and an ELM_HOME] sh bench/strgrow/time.sh
R=$(cd "$(dirname "$0")/../.." && pwd); W=$(dirname "$R"); IN=${IN:-/home/gordon/claude-tmp/str4-time}
case ${BIN:=elmficSTR4} in /*) ;; *) BIN=$W/bin/$BIN;; esac
[ -d "$IN/project" ] && [ -d "$IN/home" ] || { echo "FAIL time.sh: no $IN/project"; exit 1; }
echo "start $(date '+%F %T') load $(cut -d' ' -f1-3 /proc/loadavg); $("$BIN" version 2>&1 | head -1); $(/usr/bin/clang --version | head -1)"
python3 "$R/bench/strgrow/time.py" --bin "$BIN" --project "$IN/project" --elm-home "$IN/home" --work "$IN/work"; rc=$?
echo "end $(date '+%F %T') load $(cut -d' ' -f1-3 /proc/loadavg)"; exit $rc
