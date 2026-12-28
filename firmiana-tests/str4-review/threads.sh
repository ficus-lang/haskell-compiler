#!/bin/bash
# REV-4: src/Threads.fmn (strings that grow in place, moved and shared between processes): every build with 0 to 16 workers prints what the C
# with FIRMIANA_NO_STRGROW=1 prints on one thread; 0 objects live, no report of ThreadSanitizer, AddressSanitizer or FMN_CHECK.
#   threads.sh COMPILER ELM_HOME WORKDIR [FAULT]
# FAULT (a name of fuzz.FAULTS, or `crossed`): planted in the C with STR-4; the last line then says how many runs found it (it must not be 0).
# Run it inside one memory-limited scope.
set -u; H=$(cd "$(dirname "$0")" && pwd); E=$(realpath "$1"); export ELM_HOME=$(realpath "$2"); mkdir -p "$3/src"; cd "$3" || exit 1; F=${4:-}
cp "$H/elm.json" .; cp "$H/src/Threads.fmn" src/; bad=0
"$E" make src/Threads.fmn --rc --output=on.c > on.log 2>&1 && FIRMIANA_NO_STRGROW=1 "$E" make src/Threads.fmn --rc --output=off.c > off.log 2>&1 || { tail -20 on.log off.log; exit 1; }
grep -q 'fmn_str_append_l(' on.c && grep -q 'fmn_us_join_r(' on.c && ! grep -q 'fmn_str_append_l(' off.c || { echo "the kernels are not where they should be"; exit 1; }
if [ -n "$F" ]; then python3 - "$H" "$F" <<'EOF' || exit 1
import sys; sys.path.insert(0, sys.argv[1]); import fuzz
c = open("on.c").read(); f = sys.argv[2]
if f == "crossed":
    old = "(unsigned)(a)->cls - 2u <= FMN_MAX_CLASS - 2u"; assert c.count(old) == 1; c2 = c.replace(old, "(a)->cls != 0 && (a)->cls != 1")
else: c2 = fuzz.plant(c, f, 0)
assert c2 and c2 != c, "the fault does not apply"
open("on.c", "w").write(c2)
EOF
fi
C="-std=gnu99 -w -ffp-contract=off -DFMN_STATS -pthread"
gcc $C -O1 off.c -o off -lm & clang $C -O2 on.c -o clang -lm; wait
gcc $C -O1 -g -fsanitize=thread on.c -o tsan -lm & clang $C -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined -DFMN_NO_POOL on.c -o asan -lm; wait
gcc $C -O2 on.c -o gcc -lm & gcc $C -O1 -DFMN_CHECK on.c -o check -lm; wait
FMN_WORKERS=0 ./off > want 2> /dev/null; [ -s want ] || { echo "no reference"; exit 1; }
n=0; for b in gcc clang asan tsan check off; do for w in 0 1 2 3 4 8 16; do for i in 1 2; do
  [ -n "$F" ] && { [ $b = off ] || [ $i = 2 ] || [ $w = 1 ] || [ $w = 3 ] || [ $w = 8 ]; } && continue      # a fault: 20 runs
  ASAN_OPTIONS=detect_leaks=0 TSAN_OPTIONS=halt_on_error=0 FMN_WORKERS=$w timeout 300 ./$b > out 2> err; x=$?; n=$((n + 1))
  cmp -s out want && [ $x = 0 ] && grep -q ' live 0 ' err && ! grep -q -E 'WARNING: Thread|ERROR|faults [1-9]' err || { bad=$((bad + 1)); [ -n "$F" ] || echo "FAIL $b FMN_WORKERS=$w exit $x $(grep -m1 -E 'WARNING|ERROR|faults' err | cut -c1-200) $(tail -c 200 err | tr '\n' ' ')"; }
done; done; done
if [ -n "$F" ]; then echo "str4-review threads, fault $F: found by $bad of $n runs"; [ $bad != 0 ]; else echo "str4-review threads: $((n - bad)) ok, $bad failures"; [ $bad = 0 ]; fi
