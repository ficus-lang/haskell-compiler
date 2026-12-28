#!/bin/bash
# REV-4: do the random programs find the planted faults of fuzz.FAULTS? One line for each fault: the seeds that found it, of those where the
# text of the fault is in the program. (run.py --fault all asks the same of the attack programs, threads.sh ... FAULT of the threads.)
#   faults.sh COMPILER ELM_REF ELM_HOME [SEEDS, default 1-16]
# Run it inside one memory-limited scope. Last line: `str4-fuzz faults: N found, M missed`.
H=$(cd "$(dirname "$0")" && pwd); n=0; m=0
for f in $(python3 -c "import sys; sys.path.insert(0, '$H'); import fuzz; print(' '.join(sorted(fuzz.FAULTS)))"); do
  line=$(python3 "$H/fuzz.py" --elm "$1" --elm-ref "$2" --elm-home "$3" --seeds "${4:-1-16}" --fault "$f" 2> /dev/null | grep '^str4-fuzz fault')
  echo "$line"; case "$line" in *"found by 0 of"*|"") m=$((m + 1));; *) n=$((n + 1));; esac
done
echo "str4-fuzz faults: $n found, $m missed"
