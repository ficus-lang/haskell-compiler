#!/bin/bash
# REV-6, question 6: ../src/Wide.elm (objects of more than 255 references, Firmiana.Mono.Spill) under clang's TypeSanitizer.
#   tysan.sh ELM ELM_HOME TYSAN_LIB [CLANG]      TYSAN_LIB: libclang_rt.tysan-x86_64.a of the clang's major version (firmiana-tests/alias/run.py finds one)
# Prints the number of reports and their kinds. On 1 January 2027 (elmficINTEG43): 115, all in fmn_free_slow, which reads the member x0 (the
# pointer to a spill cell, declared as a pointer to an unnamed struct) as fmn_ref. -DFMN_NO_REUSE: cells used again in place are not counted.
set -eu
ELM=$(realpath "$1"); export ELM_HOME=$(realpath "$2"); LIB=$(realpath "$3"); CLANG=${4:-/usr/bin/clang}; HERE=$(cd "$(dirname "$0")" && pwd)
D=$(mktemp -d -p "${TMPDIR:-/tmp}" tysan-XXXXXX); mkdir "$D/src"; cp "$HERE/../elm.json" "$D"; cp "$HERE/../src/Wide.elm" "$D/src"; cd "$D"
"$ELM" make src/Wide.elm --output=Wide.c --rc > make.log 2>&1
"$CLANG" -std=c99 -ffp-contract=off -fno-math-errno -w -O1 -g -fsanitize=type -DFMN_NO_POOL -DFMN_NO_REUSE -c Wide.c -o Wide.o
"$CLANG" Wide.o -o Wide.tysan -Wl,--whole-archive "$LIB" -Wl,--no-whole-archive -Wl,--export-dynamic -lm -lpthread -ldl -lrt -lresolv
./Wide.tysan > out.txt 2> err.txt || true
echo "tysan: $(grep -c 'ERROR: TypeSanitizer' err.txt) reports"
grep -A1 'ERROR: TypeSanitizer' err.txt | grep -v '^--\|ERROR' | sed 's/0x[0-9a-f]*/ADDR/g' | sort | uniq -c | sort -rn
grep -A3 'ERROR: TypeSanitizer' err.txt | grep '#0' | sed 's/.* in \([a-z_0-9]*\) .*/\1/' | sort | uniq -c
cd /; rm -rf "$D"
