#!/bin/bash
# REV-1: src/Threads.fmn (closures with typed entries shared by processes and handed over in messages): every build with 0 to 16 workers prints
# what the program without the passes prints on one thread, 0 objects live, no report. Run it inside one memory-limited scope.
#   threads.sh COMPILER ELM_HOME WORKDIR
set -u; H=$(cd "$(dirname "$0")" && pwd); E=$(realpath "$1"); export ELM_HOME=$(realpath "$2"); mkdir -p "$3/src"; cd "$3" || exit 1
cp "$H/elm.json" .; cp "$H/src/Threads.fmn" src/; bad=0
"$E" make src/Threads.fmn --rc --output=on.c > on.log 2>&1 && env FIRMIANA_NO_CLORET=1 FIRMIANA_NO_KNOWN_CAPS=1 "$E" make src/Threads.fmn --rc --output=off.c > off.log 2>&1 || { tail -20 on.log off.log; exit 1; }
C="-std=gnu99 -w -ffp-contract=off -DFMN_STATS -pthread"
gcc $C -O2 on.c -o o2 -lm & gcc $C -O1 -g -fsanitize=thread on.c -o tsan -lm; wait
gcc $C -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined -DFMN_NO_POOL on.c -o asan -lm & gcc $C -O1 -DFMN_CHECK on.c -o check -lm; wait
clang $C -O2 on.c -o clang -lm & gcc $C -O2 off.c -o off -lm; wait
FMN_WORKERS=0 ./off > want 2> /dev/null; [ -s want ] || { echo "no reference"; exit 1; }
for b in o2 clang off asan tsan check; do for w in 0 1 2 8 16; do for i in 1 2 3; do
  FMN_WORKERS=$w timeout 60 ./$b > out 2> err; x=$?
  cmp -s out want && [ $x = 0 ] && grep -q ' live 0 ' err && ! grep -q -E 'WARNING: Thread|ERROR|faults [1-9]' err || { bad=1; echo "FAIL $b FMN_WORKERS=$w exit $x $(tail -c 300 err)"; }
done; done; done
[ $bad = 0 ] && echo "clo-review threads: ok"; exit $bad
